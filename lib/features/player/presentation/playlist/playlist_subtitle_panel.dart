import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/presentation/app_presentation_providers.dart';
import '../../../../app/state/app_runtime_providers.dart';
import '../../../../app/state/subtitle_settings_provider.dart';
import '../../../../app/theme/app_design_tokens.dart';
import '../../../../app/theme/app_styles.dart';
import '../../../../core/media/path_matcher.dart';
import '../../../../core/media/subtitle_parser.dart';
import '../../../../core/logging/app_log_service.dart';
import '../../../../core/widgets/app_entry_ink_well.dart';
import '../../../../core/widgets/app_transitions.dart';
import '../../../../core/ui/ui_interaction_coordinator.dart';
import '../../application/playback_session_snapshot.dart';
import '../../application/playback_subtitle_service.dart';
import '../playback_error_text.dart';
import '../playback_position_ui_gate.dart';
import '../playback_providers.dart';
import 'playlist_shared_helpers.dart';

import 'timeline_subtitle_view.dart';
export 'timeline_subtitle_view.dart' show TimelineSubtitleView;

/// Subscribes to [PlaybackSubtitleService] and a [PlaybackPositionUiGate] to
/// rebuild with the active subtitle cue text for the current playback position.
class PlaybackSubtitleCueBuilder extends ConsumerStatefulWidget {
  const PlaybackSubtitleCueBuilder({
    super.key,
    required this.session,
    required this.builder,
    this.positionGate,
    this.distinguishCueGaps = false,
  });

  /// Emit an empty string between cues, reserving null for absent subtitles.
  final bool distinguishCueGaps;
  final PlaybackSessionSnapshot session;
  final PlaybackPositionUiGate? positionGate;
  final Widget Function(BuildContext context, String? subtitleText) builder;

  @override
  ConsumerState<PlaybackSubtitleCueBuilder> createState() =>
      _PlaybackSubtitleCueBuilderState();
}

class _PlaybackSubtitleCueBuilderState
    extends ConsumerState<PlaybackSubtitleCueBuilder> {
  late final PlaybackSubtitleService _subtitleService;
  late PlaybackPositionUiGate _positionGate;
  late bool _ownsPositionGate;
  SubtitleDisplayMode _mode = SubtitleDisplayMode.bilingual;
  ({SubtitleCue? cue, Duration? validStart, Duration? validEnd})? _window;
  SubtitleTrack? _subtitleTrack;
  String? _loadedPath;
  String? _subtitleText;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _ownsPositionGate = widget.positionGate == null;
    _positionGate =
        (widget.positionGate ??
              PlaybackPositionUiGate(
                session: widget.session,
                includeBufferedPosition: false,
              ))
          ..addListener(_handlePositionTick);
    _subtitleService = ref.read(playbackSubtitleServiceProvider)
      ..addListener(_handleSubtitleServiceChanged);
    _loadTrack(notify: false);
  }

  @override
  void didUpdateWidget(covariant PlaybackSubtitleCueBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.positionGate != oldWidget.positionGate) {
      _positionGate.removeListener(_handlePositionTick);
      if (_ownsPositionGate) _positionGate.dispose();
      _ownsPositionGate = widget.positionGate == null;
      _positionGate =
          (widget.positionGate ??
                PlaybackPositionUiGate(
                  session: widget.session,
                  includeBufferedPosition: false,
                ))
            ..addListener(_handlePositionTick);
      if (_ownsPositionGate) {
        _positionGate.tickerModeEnabled = TickerMode.valuesOf(context).enabled;
      }
      _updateText();
    } else if (_ownsPositionGate && oldWidget.session != widget.session) {
      _positionGate.updateSession(widget.session);
    }
    if (oldWidget.session.id != widget.session.id ||
        _loadedPath != widget.session.currentTrackPath) {
      _loadTrack();
    } else if (oldWidget.distinguishCueGaps != widget.distinguishCueGaps) {
      _window = null;
      _updateText(notify: false);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ownsPositionGate) {
      _positionGate.tickerModeEnabled = TickerMode.valuesOf(context).enabled;
    }
  }

  @override
  void dispose() {
    _loadGeneration++;
    _subtitleService.removeListener(_handleSubtitleServiceChanged);
    _positionGate.removeListener(_handlePositionTick);
    if (_ownsPositionGate) _positionGate.dispose();
    super.dispose();
  }

  void _handlePositionTick() => _updateText();

  void _handleSubtitleServiceChanged() {
    if (!mounted) return;
    final trackPath = widget.session.currentTrackPath;
    if (trackPath.isEmpty) return;
    if (_subtitleService.hasResult(trackPath)) {
      final updated = _subtitleService.trackSync(trackPath);
      if (!identical(_subtitleTrack, updated) ||
          _subtitleTrack?.offset != updated?.offset) {
        _subtitleTrack = updated;
        _window = null;
        _updateText();
      }
    } else if (!_subtitleService.isLoading(trackPath)) {
      _loadTrack();
    }
  }

  void _loadTrack({bool notify = true}) {
    final generation = ++_loadGeneration;
    final trackPath = widget.session.currentTrackPath;
    _loadedPath = trackPath;
    _window = null;
    if (trackPath.isEmpty) {
      _subtitleTrack = null;
      _setText(null, notify: notify);
      return;
    }
    if (_subtitleService.hasResult(trackPath)) {
      _subtitleTrack = _subtitleService.trackSync(trackPath);
      _updateText(notify: notify);
      return;
    }
    _subtitleTrack = null;
    _setText(null, notify: notify);
    unawaited(
      _subtitleService.load(trackPath).then((track) {
        if (!mounted ||
            generation != _loadGeneration ||
            _loadedPath != trackPath) {
          return;
        }
        _subtitleTrack = track;
        _window = null;
        _updateText();
      }),
    );
  }

  void _updateText({bool notify = true}) {
    final track = _subtitleTrack;
    final position = _positionGate.value.position;
    final window = _window;
    if (track != null && window != null) {
      final time = position - track.offset;
      if ((window.validStart == null || time >= window.validStart!) &&
          (window.validEnd == null || time < window.validEnd!)) {
        return;
      }
    }
    _window = track?.cueWindowAt(position);
    final nextText = _window?.cue?.displayTextForMode(_mode).trim();
    final gap =
        widget.distinguishCueGaps &&
        nextText == null &&
        track != null &&
        track.cues.isNotEmpty;
    _setText(gap ? '' : nextText, notify: notify);
  }

  void _setText(String? nextText, {bool notify = true}) {
    if (_subtitleText == nextText) return;
    if (notify && mounted) {
      setState(() => _subtitleText = nextText);
    } else {
      _subtitleText = nextText;
    }
  }

  @override
  Widget build(BuildContext context) {
    final mode = ref.watch(
      subtitleSettingsProvider.select((s) => s.displayMode),
    );
    if (mode != _mode) {
      _mode = mode;
      _window = null;
      _updateText(notify: false);
    }
    return widget.builder(context, _subtitleText);
  }
}

class SessionSubtitlePanel extends ConsumerStatefulWidget {
  const SessionSubtitlePanel({
    super.key,
    required this.session,
    this.subtitleEnabled = true,
    this.isLandscape = false,
    this.transitionActive,
    this.onOpenSubtitleMenu,
  });

  final PlaybackSessionSnapshot session;
  final bool subtitleEnabled;
  final bool isLandscape;
  final ValueListenable<bool>? transitionActive;
  final VoidCallback? onOpenSubtitleMenu;

  @override
  ConsumerState<SessionSubtitlePanel> createState() =>
      _SessionSubtitlePanelState();
}

class _SessionSubtitlePanelState extends ConsumerState<SessionSubtitlePanel> {
  late final PlaybackPositionUiGate _positionGate;
  final ValueNotifier<int> _playbackSubtitleIndexNotifier = ValueNotifier<int>(
    0,
  );
  SubtitleTrack? _subtitleTrack;
  SubtitleTrack? _subtitleAwaitingFirstFrame;
  SubtitleTrack? _cachedTimelineTrack;
  int? _cachedTimelineIndex;
  Duration? _cachedTimelineStart;
  Duration? _cachedTimelineEnd;
  String? _loadedPath;
  bool _tickerModeEnabled = true;
  int _loadGeneration = 0;
  late final String _commitKey = 'detail_subtitle_${identityHashCode(this)}';
  VoidCallback? _pendingSubtitle;
  late final PlaybackSubtitleService _subtitleService;

  @override
  void initState() {
    super.initState();
    widget.transitionActive?.addListener(_schedulePendingSubtitle);
    _positionGate = PlaybackPositionUiGate(
      session: widget.session,
      includeBufferedPosition: false,
    )..addListener(_handlePositionTick);
    _subtitleService = ref.read(playbackSubtitleServiceProvider)
      ..addListener(_handleSubtitleServiceChanged);
    if (widget.subtitleEnabled) {
      _scheduleSubtitleTrackLoad();
    }
  }

  @override
  void didUpdateWidget(covariant SessionSubtitlePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transitionActive != widget.transitionActive) {
      oldWidget.transitionActive?.removeListener(_schedulePendingSubtitle);
      widget.transitionActive?.addListener(_schedulePendingSubtitle);
      _schedulePendingSubtitle();
    }
    if (oldWidget.session != widget.session) {
      _positionGate.updateSession(widget.session);
    }
    if (oldWidget.session.id != widget.session.id ||
        _loadedPath != widget.session.currentTrackPath ||
        oldWidget.subtitleEnabled != widget.subtitleEnabled) {
      _loadGeneration++;
      _pendingSubtitle = null;
      UiInteractionCoordinator.instance.cancelCommit(_commitKey);
    }
    if (oldWidget.session.id != widget.session.id ||
        _loadedPath != widget.session.currentTrackPath ||
        (!oldWidget.subtitleEnabled && widget.subtitleEnabled)) {
      if (widget.subtitleEnabled) {
        _scheduleSubtitleTrackLoad();
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextTickerMode = TickerMode.valuesOf(context).enabled;
    if (_tickerModeEnabled == nextTickerMode) return;
    _tickerModeEnabled = nextTickerMode;
    _positionGate.tickerModeEnabled = nextTickerMode;
    if (nextTickerMode) _handlePositionTick();
  }

  @override
  void dispose() {
    _loadGeneration++;
    _pendingSubtitle = null;
    _subtitleService.removeListener(_handleSubtitleServiceChanged);
    widget.transitionActive?.removeListener(_schedulePendingSubtitle);
    UiInteractionCoordinator.instance.cancelCommit(_commitKey);
    _positionGate
      ..removeListener(_handlePositionTick)
      ..dispose();
    _playbackSubtitleIndexNotifier.dispose();
    super.dispose();
  }

  void _handlePositionTick() {
    _updateSubtitleIndex(_positionGate.value.position);
  }

  void _scheduleSubtitleTrackLoad() {
    final generation = ++_loadGeneration;
    final sessionId = widget.session.id;
    _pendingSubtitle = null;
    UiInteractionCoordinator.instance.cancelCommit(_commitKey);
    final trackPath = widget.session.currentTrackPath;
    final isTrackChanged = _loadedPath != trackPath;
    _loadedPath = trackPath;
    if (isTrackChanged) {
      _playbackSubtitleIndexNotifier.value = 0;
      setState(() {
        _subtitleTrack = null;
        _subtitleAwaitingFirstFrame = null;
      });
    }
    final subtitles = _subtitleService;
    if (subtitles.hasResult(trackPath)) {
      _applySubtitleTrack(
        trackPath,
        subtitles.trackSync(trackPath),
        cached: true,
      );
      return;
    }
    void load() {
      unawaited(
        subtitles
            .load(trackPath)
            .then(
              (track) {
                if (!mounted ||
                    generation != _loadGeneration ||
                    sessionId != widget.session.id ||
                    !widget.subtitleEnabled) {
                  return;
                }
                _pendingSubtitle = () => _applySubtitleTrack(trackPath, track);
                _schedulePendingSubtitle();
              },
              onError: (Object error, StackTrace stack) {
                if (!mounted || generation != _loadGeneration) return;
                AppLogService.warning(
                  'Detail subtitle failed to load',
                  error: error,
                  stackTrace: stack,
                );
              },
            ),
      );
    }

    // Defer the read/decoding and service notifications as well as the result.
    // Cached subtitles above remain available in the very first route frame.
    if (widget.transitionActive?.value == true ||
        UiInteractionCoordinator.instance.isInteracting) {
      _pendingSubtitle = load;
      _schedulePendingSubtitle();
    } else {
      load();
    }
  }

  void _schedulePendingSubtitle() {
    if (_pendingSubtitle == null || widget.transitionActive?.value == true) {
      return;
    }
    final generation = _loadGeneration;
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _commitKey,
      structural: true,
      commit: () {
        if (!mounted ||
            generation != _loadGeneration ||
            widget.transitionActive?.value == true) {
          return;
        }
        final apply = _pendingSubtitle;
        _pendingSubtitle = null;
        apply?.call();
      },
    );
  }

  void _handleSubtitleServiceChanged() {
    if (!mounted || !widget.subtitleEnabled) return;
    final trackPath = widget.session.currentTrackPath;
    final subtitles = _subtitleService;
    if (subtitles.hasResult(trackPath)) {
      final updated = subtitles.trackSync(trackPath);
      if (!identical(_subtitleTrack, updated) ||
          _subtitleTrack?.offset != updated?.offset) {
        _pendingSubtitle = () => _applySubtitleTrack(trackPath, updated);
        _schedulePendingSubtitle();
      }
    } else if (!subtitles.isLoading(trackPath)) {
      _scheduleSubtitleTrackLoad();
    }
  }

  void _applySubtitleTrack(
    String trackPath,
    SubtitleTrack? track, {
    bool cached = false,
  }) {
    if (!mounted || _loadedPath != trackPath) return;
    if (identical(_subtitleTrack, track) && track != null) return;
    final initialIndex =
        _timelineSubtitleIndexAt(track, _positionGate.value.position) ?? 0;
    _playbackSubtitleIndexNotifier.value = initialIndex;
    setState(() {
      // A cold result replaces the loading state only after the timeline has
      // painted the first viewport at the current cue.
      final needsPreparation =
          _subtitleAwaitingFirstFrame != null ||
          (!cached && _subtitleTrack?.timelineCues.isNotEmpty != true);
      _subtitleAwaitingFirstFrame =
          needsPreparation && track?.timelineCues.isNotEmpty == true
          ? track
          : null;
      _subtitleTrack = track;
    });
  }

  void _updateSubtitleIndex(Duration position) {
    if (!_tickerModeEnabled) return;
    final track = _subtitleTrack;
    if (track == null || track.timelineCues.isEmpty) return;
    final nextIndex = _timelineSubtitleIndexAt(track, position) ?? 0;
    if (_playbackSubtitleIndexNotifier.value == nextIndex) return;
    _playbackSubtitleIndexNotifier.value = nextIndex;
  }

  int? _timelineSubtitleIndexAt(SubtitleTrack? track, Duration position) {
    if (track == null) {
      _cachedTimelineTrack = null;
      _cachedTimelineIndex = null;
      _cachedTimelineStart = null;
      _cachedTimelineEnd = null;
      return null;
    }
    final effectivePosition = position - track.offset;
    if (identical(track, _cachedTimelineTrack) &&
        _cachedTimelineIndex != null &&
        (_cachedTimelineStart == null ||
            effectivePosition >= _cachedTimelineStart!) &&
        (_cachedTimelineEnd == null ||
            effectivePosition < _cachedTimelineEnd!)) {
      return _cachedTimelineIndex;
    }
    final resolved = track.timelineCueWindowAt(position);
    _cachedTimelineTrack = track;
    if (resolved == null) {
      _cachedTimelineIndex = null;
      _cachedTimelineStart = null;
      _cachedTimelineEnd = null;
      return null;
    }
    _cachedTimelineIndex = resolved.index;
    _cachedTimelineStart = resolved.validStart;
    _cachedTimelineEnd = resolved.validEnd;
    return resolved.index;
  }

  @override
  Widget build(BuildContext context) {
    final detail = ref.watch(
      sessionDetailTransportProvider(widget.session.id).select(
        (state) => (
          state == null ? widget.session.playbackError : state.playbackError,
          state?.isLoading ?? widget.session.isLoading,
        ),
      ),
    );
    final playbackError = detail.$1;
    final isLoading = detail.$2;
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final transitionDuration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : kAppFadeDuration;

    Widget? content;
    var preparingTimeline = false;
    final subtitleTrack = _subtitleTrack;
    final trackPath = widget.session.currentTrackPath;
    final subtitles = _subtitleService;
    final hasTrack = trackPath.isNotEmpty;
    final hasResult = hasTrack && subtitles.hasResult(trackPath);
    final isSubtitlePending =
        hasTrack &&
        (isLoading ||
            _pendingSubtitle != null ||
            !hasResult ||
            (subtitleTrack == null && subtitles.isLoading(trackPath)));
    Widget emptySubtitle() {
      final mutedColor = sessionDetailForeground(
        Theme.of(context).colorScheme,
        SessionDetailForegroundLevel.muted,
        darkFallback: Theme.of(
          context,
        ).colorScheme.onSurface.withValues(alpha: 0.6),
      );
      final label = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.subtitles_rounded,
            size: 16,
            color: mutedColor.withValues(alpha: mutedColor.a * 0.85),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              i18n.tr('no_subtitle_for_track'),
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: mutedColor, fontSize: 14),
            ),
          ),
        ],
      );
      final onOpenSubtitleMenu = widget.onOpenSubtitleMenu;
      return Align(
        key: const ValueKey('subtitle_empty'),
        alignment: widget.isLandscape ? Alignment.centerLeft : Alignment.center,
        child: onOpenSubtitleMenu == null
            ? Padding(
                padding: EdgeInsets.only(
                  left: widget.isLandscape ? landscapeDetailTextInset : 0,
                ),
                child: label,
              )
            : Padding(
                padding: EdgeInsets.only(
                  left: widget.isLandscape ? landscapeDetailTextInset : 0,
                ),
                child: Material(
                  shape: StadiumBorder(
                    side: BorderSide(
                      color: appOverlayBorderColor(
                        Theme.of(context).colorScheme,
                        AppDesignTokens.of(context),
                      ),
                      width: 0.75,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  color: Theme.of(
                    context,
                  ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.42),
                  child: AppEntryInkWell(
                    borderRadius: BorderRadius.circular(
                      AppDesignTokens.of(context).radiusCapsule,
                    ),
                    onTap: onOpenSubtitleMenu,
                    child: Padding(
                      padding: AppControlMetrics.pillPadding,
                      child: label,
                    ),
                  ),
                ),
              ),
      );
    }

    final currentTrack = hasTrack
        ? ref.read(audioPathCoordinatorProvider).trackByPath(trackPath)
        : null;
    if (playbackError != null) {
      content = Align(
        key: const ValueKey('subtitle_error'),
        alignment: widget.isLandscape ? Alignment.centerLeft : Alignment.center,
        child: Padding(
          padding: widget.isLandscape
              ? const EdgeInsets.only(left: landscapeDetailTextInset, right: 16)
              : const EdgeInsets.symmetric(horizontal: 24),
          child: Text(
            localizedPlaybackErrorText(
              i18n,
              playbackError,
              useAsmrOneText: currentTrack?.isRemoteAsmr ?? false,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: widget.isLandscape ? TextAlign.left : TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.error,
              fontWeight: FontWeight.w600,
              fontSize: 14,
              height: 1.3,
            ),
          ),
        ),
      );
    } else if (!widget.subtitleEnabled) {
      final mutedColor = sessionDetailForeground(
        Theme.of(context).colorScheme,
        SessionDetailForegroundLevel.muted,
        darkFallback: Theme.of(
          context,
        ).colorScheme.onSurface.withValues(alpha: 0.6),
      );
      content = Align(
        key: const ValueKey('subtitle_hidden'),
        alignment: widget.isLandscape ? Alignment.centerLeft : Alignment.center,
        child: Padding(
          padding: EdgeInsets.only(
            left: widget.isLandscape ? landscapeDetailTextInset : 0,
          ),
          child: Material(
            shape: StadiumBorder(
              side: BorderSide(
                color: appOverlayBorderColor(
                  Theme.of(context).colorScheme,
                  AppDesignTokens.of(context),
                ),
                width: 0.75,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            color: Theme.of(
              context,
            ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.42),
            child: AppEntryInkWell(
              borderRadius: BorderRadius.circular(
                AppDesignTokens.of(context).radiusCapsule,
              ),
              onTap: () => ref
                  .read(subtitleSettingsProvider.notifier)
                  .ensureSubtitlesEnabled(widget.session.id),
              child: Padding(
                padding: AppControlMetrics.pillPadding,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.subtitles_off_rounded,
                      size: 16,
                      color: mutedColor,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        i18n.tr('subtitle_hidden_for_track'),
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: mutedColor,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    } else if (subtitleTrack != null && subtitleTrack.timelineCues.isNotEmpty) {
      preparingTimeline = identical(_subtitleAwaitingFirstFrame, subtitleTrack);
      // Resuming the same audio can prepare its source again while subtitles
      // are already available.
      final segments = ref.watch(playbackTimeSegmentServiceProvider);
      final mode = ref.watch(
        subtitleSettingsProvider.select((s) => s.displayMode),
      );
      final id = widget.session.id;
      final track = ref
          .read(audioPathCoordinatorProvider)
          .sessionTrackForPath(id, trackPath);
      final key = track == null
          ? PathMatcher.normalize(trackPath)
          : segments.trackKeyForTrack(track);
      Duration adjusted(Duration time) {
        final target = time + subtitleTrack.offset;
        if (target.isNegative) return Duration.zero;
        final duration = widget.session.duration;
        return duration != null && duration > Duration.zero && target > duration
            ? duration
            : target;
      }

      content = StreamBuilder<void>(
        key: ValueKey<Object>((id, subtitleTrack)),
        stream: segments.loopStateChanged,
        builder: (context, _) {
          final loop = segments.tempLoopForSession(id, trackKey: key);
          bool active(SubtitleCue cue) =>
              loop != null &&
              loop.isActive &&
              loop.pointA == adjusted(cue.start) &&
              loop.pointB == adjusted(cue.end);
          return TimelineSubtitleView(
            displayMode: mode,
            isRepeating: active,
            canRepeat: (cue) => adjusted(cue.end) > adjusted(cue.start),
            onRepeat: (cue) {
              if (active(cue)) {
                segments.clearTempLoop(id);
              } else {
                segments.setTempLoopRange(
                  id,
                  start: adjusted(cue.start),
                  end: adjusted(cue.end),
                );
              }
            },
            cues: subtitleTrack.timelineCues,
            isLandscape: widget.isLandscape,
            playbackSubtitleIndexListenable: _playbackSubtitleIndexNotifier,
            onInitialFrameReady: preparingTimeline
                ? () {
                    if (mounted &&
                        identical(_subtitleAwaitingFirstFrame, subtitleTrack)) {
                      setState(() => _subtitleAwaitingFirstFrame = null);
                    }
                  }
                : null,
            onSeek: (position) => ref
                .read(playbackFacadeProvider)
                .seekSession(id, adjusted(position)),
          );
        },
      );
    } else if (!isSubtitlePending) {
      content = emptySubtitle();
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final fit = constraints.maxHeight.isFinite
            ? StackFit.expand
            : StackFit.loose;
        final animatedContent = AnimatedSwitcher(
          duration: transitionDuration,
          switchInCurve: kAppFadeCurve,
          switchOutCurve: kAppFadeCurve,
          layoutBuilder: (currentChild, previousChildren) {
            return Stack(
              alignment: Alignment.center,
              fit: fit,
              children: [...previousChildren, ?currentChild],
            );
          },
          child: content,
        );
        final transition = PlaceholderContentTransition(
          showPlaceholder: content == null || preparingTimeline,
          maintainContent: preparingTimeline,
          prepareContentPaint: true,
          duration: transitionDuration,
          curve: kAppFadeCurve,
          fit: fit,
          alignment: Alignment.center,
          placeholder: SessionSubtitlePlaceholder(
            key: const ValueKey('subtitle_loading'),
            isLandscape: widget.isLandscape,
          ),
          content: animatedContent,
        );

        if (constraints.maxHeight.isFinite) {
          return SizedBox.expand(child: transition);
        }

        return AnimatedSize(
          duration: transitionDuration,
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: transition,
        );
      },
    );
  }
}

class SessionSubtitlePlaceholder extends StatelessWidget {
  const SessionSubtitlePlaceholder({super.key, this.isLandscape = false});

  final bool isLandscape;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final centerColor = Color.lerp(
      cs.onSurface,
      cs.primary,
      0.35,
    )!.withValues(alpha: isDark ? 0.18 : 0.15);
    final nearColor = cs.onSurface.withValues(alpha: isDark ? 0.09 : 0.08);
    final farColor = cs.onSurface.withValues(alpha: isDark ? 0.045 : 0.04);
    final colors = [farColor, nearColor, centerColor, nearColor, farColor];

    return LayoutBuilder(
      builder: (context, constraints) {
        final horizontalInset = isLandscape
            ? landscapeDetailTextInset + 20.0
            : 40.0;
        final availableWidth = constraints.maxWidth.isFinite
            ? max(0.0, constraints.maxWidth - horizontalInset)
            : 220.0;
        final centerWidth = min(220.0, max(80.0, availableWidth * 0.62));
        final topWidth = min(
          centerWidth * 0.74,
          max(60.0, availableWidth * 0.46),
        );
        final bottomWidth = min(
          centerWidth * 0.82,
          max(70.0, availableWidth * 0.52),
        );
        final widths = [
          topWidth * 0.72,
          topWidth,
          centerWidth,
          bottomWidth,
          bottomWidth * 0.68,
        ];
        final alignment = isLandscape ? Alignment.centerLeft : Alignment.center;

        return Align(
          alignment: alignment,
          child: Padding(
            padding: EdgeInsets.only(
              left: isLandscape ? landscapeDetailTextInset : 20,
              right: 20,
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: alignment,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: isLandscape
                    ? CrossAxisAlignment.start
                    : CrossAxisAlignment.center,
                spacing: AppSpacing.md,
                children: [
                  for (final (index, width) in widths.indexed)
                    _buildPlaceholderBar(
                      width: width,
                      height: index == 2 ? 12.0 : 10.0,
                      color: colors[index],
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPlaceholderBar({
    required double width,
    required double height,
    required Color color,
  }) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(height / 2),
    ),
  );
}
