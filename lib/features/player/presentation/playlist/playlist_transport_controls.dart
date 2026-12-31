import '../../../../core/ui/color_contrast.dart';
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, PointerEvent, kPrimaryButton;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/presentation/app_presentation_providers.dart';
import '../../../../app/state/app_runtime_providers.dart';
import '../../../../app/theme/app_design_tokens.dart';
import '../../../../app/theme/app_styles.dart';
import '../../../../core/persistence/app_preferences.dart';
import '../../../../core/ui/ui_interaction_coordinator.dart';
import '../../../../core/widgets/app_buttons.dart';
import '../../../../core/widgets/app_edit_panel.dart';
import '../../../../core/widgets/app_entry_ink_well.dart';
import '../../../../core/widgets/app_feedback.dart';
import '../../../../core/widgets/app_glass_surface.dart';
import '../../../../core/widgets/app_transitions.dart';
import '../../../../core/widgets/interaction_effects.dart';
import '../../../../core/widgets/horizontal_edge_fade_scroll.dart';
import '../../application/playback_facade.dart';
import '../../application/playback_session_snapshot.dart';
import 'playlist_loop_widgets.dart';
import 'playlist_shared_helpers.dart';
import 'session_detail_theme.dart';

const double _kPlaybackPrimaryControlsMaxWidth = 380;
// Six 46x40px capsule buttons and 3px concentric insets on each side
// yield a 46px-tall (23px-radius) bar around the 20px-radius end caps.
const double playbackSecondaryControlsWidth = 282;
// Six 40x40px circular action buttons plus one 40x40px expand/collapse toggle
// button and 3px concentric insets yield a 46x286px vertical capsule.
const double playbackSecondaryControlsVerticalHeight = 286;

({
  double skipIconSize,
  double sideButtonSize,
  double playIconSize,
  double playButtonSize,
  double outerInset,
})
_portraitPrimaryTransportMetrics(double availableWidth) {
  final double skipIconSize;
  final double sideButtonSize;
  final double playIconSize;
  final double playButtonSize;
  if (availableWidth < 280) {
    final scale = (availableWidth / 280.0).clamp(0.65, 1.0);
    skipIconSize = 27.0 * scale;
    sideButtonSize = 46.0 * scale;
    playIconSize = 46.0 * scale;
    playButtonSize = 68.0 * scale;
  } else {
    final compact = availableWidth < 400;
    skipIconSize = compact ? 27.0 : 30.0;
    sideButtonSize = compact ? 46.0 : 50.0;
    playIconSize = compact ? 46.0 : 54.0;
    playButtonSize = compact ? 68.0 : 74.0;
  }
  final buttonsWidth = sideButtonSize * 4 + playButtonSize;
  // Matches MainAxisAlignment.spaceEvenly across 5 transport buttons (6 gaps).
  final outerInset = availableWidth <= 0
      ? 0.0
      : max(0.0, (availableWidth - buttonsWidth) / 6);
  return (
    skipIconSize: skipIconSize,
    sideButtonSize: sideButtonSize,
    playIconSize: playIconSize,
    playButtonSize: playButtonSize,
    outerInset: outerInset,
  );
}

class TransportPlaybackControlPanel extends StatelessWidget {
  static const _portraitSecondaryTopPadding = 8.0;
  static const portraitHeight =
      PrimaryPlaybackControls.portraitHeight +
      _portraitSecondaryTopPadding +
      PlaybackSecondaryControlSurface.height;

  const TransportPlaybackControlPanel({
    super.key,
    required this.session,
    required this.playback,
    required this.hasSiblings,
    required this.segmentPanelExpanded,
    required this.hasSubtitle,
    required this.subtitleEnabled,
    required this.subtitleGlobalEnabled,
    required this.onShowTrackSwitcher,
    required this.onOpenFeatures,
    this.onToggleSubtitle,
    this.onToggleGlobalSubtitle,
    this.onShowSubtitleMenu,
    this.onShowWorkDetail,
    this.isLandscape = false,
    this.showPrimaryControls = true,
    this.transitionActive,
  });

  final PlaybackSessionSnapshot session;
  final PlaybackFacade playback;
  final bool hasSiblings;
  final bool segmentPanelExpanded;
  final bool hasSubtitle;
  final bool subtitleEnabled;
  final bool subtitleGlobalEnabled;
  final VoidCallback onShowTrackSwitcher;
  final VoidCallback onOpenFeatures;
  final VoidCallback? onToggleSubtitle;
  final VoidCallback? onToggleGlobalSubtitle;
  final VoidCallback? onShowSubtitleMenu;
  final VoidCallback? onShowWorkDetail;
  final bool isLandscape;
  final bool showPrimaryControls;
  final ValueListenable<bool>? transitionActive;

  @override
  Widget build(BuildContext context) {
    final secondarySwitcher = AnimatedSwitcher(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : kAppFadeDuration,
      reverseDuration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : kAppMotionFast,
      switchInCurve: kAppFadeCurve,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) => isLandscape
          ? FadeTransition(opacity: animation, child: child)
          : SizeTransition(
              sizeFactor: animation,
              axisAlignment: -1.0,
              child: SizedBox(
                width: double.infinity,
                child: Center(
                  child: FadeTransition(opacity: animation, child: child),
                ),
              ),
            ),
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: Alignment.center,
        children: [
          for (final child in previousChildren)
            ExcludeFocus(
              child: ExcludeSemantics(child: IgnorePointer(child: child)),
            ),
          ?currentChild,
        ],
      ),
      child: (isLandscape || !segmentPanelExpanded)
          ? KeyedSubtree(
              key: ValueKey('secondary_${session.id}'),
              child: _PlaybackSecondaryControls(
                session: session,
                playback: playback,
                hasSiblings: hasSiblings,
                segmentPanelExpanded: segmentPanelExpanded,
                hasSubtitle: hasSubtitle,
                subtitleEnabled: subtitleEnabled,
                subtitleGlobalEnabled: subtitleGlobalEnabled,
                isLandscape: isLandscape,
                transitionActive: transitionActive,
                onShowTrackSwitcher: onShowTrackSwitcher,
                onOpenFeatures: onOpenFeatures,
                onToggleSubtitle: onToggleSubtitle,
                onToggleGlobalSubtitle: onToggleGlobalSubtitle,
                onShowSubtitleMenu: onShowSubtitleMenu,
                onShowWorkDetail: onShowWorkDetail,
              ),
            )
          : const SizedBox.shrink(key: ValueKey<String>('secondary_hidden')),
    );
    if (!showPrimaryControls) {
      return secondarySwitcher;
    }
    return Column(
      children: [
        PrimaryPlaybackControls(
          session: session,
          playback: playback,
          isLandscape: isLandscape,
        ),
        secondarySwitcher,
      ],
    );
  }
}

class PrimaryPlaybackControls extends ConsumerStatefulWidget {
  static const portraitHeight = 84.0;
  static const landscapeHeight = 56.0;
  static const compactLandscapeHeight = 48.0;

  const PrimaryPlaybackControls({
    super.key,
    required this.session,
    required this.playback,
    this.isLandscape = false,
    this.compactLandscape = false,
    this.dock = false,
    this.flatPlayButton = false,
  });

  final PlaybackSessionSnapshot session;
  final PlaybackFacade playback;
  final bool isLandscape;
  final bool compactLandscape;
  final bool dock;
  final bool flatPlayButton;

  @override
  ConsumerState<PrimaryPlaybackControls> createState() =>
      _PrimaryPlaybackControlsState();
}

class _PrimaryPlaybackControlsState
    extends ConsumerState<PrimaryPlaybackControls> {
  static const _rewindOffset = Duration(seconds: -5);
  static const _forwardOffset = Duration(seconds: 5);
  static const _seekRepeatInterval = Duration(milliseconds: 300);

  late final AppLifecycleListener _lifecycle;
  Timer? _seekRepeatTimer;
  Duration? _heldSeekOffset;
  bool _repeatSeekInFlight = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state != AppLifecycleState.resumed) _stopSeekRepeat();
      },
    );
  }

  @override
  void didUpdateWidget(covariant PrimaryPlaybackControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.playback != oldWidget.playback ||
        widget.session.id != oldWidget.session.id ||
        widget.session.currentTrackPath != oldWidget.session.currentTrackPath ||
        widget.session.currentQueueIndex !=
            oldWidget.session.currentQueueIndex) {
      _stopSeekRepeat();
    }
  }

  @override
  void deactivate() {
    _stopSeekRepeat();
    super.deactivate();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _stopSeekRepeat();
    super.dispose();
  }

  void _seekOnce(Duration offset) {
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    unawaited(widget.playback.seekSessionByOffset(widget.session.id, offset));
  }

  void _startSeekRepeat(Duration offset) {
    final lifecycleState = WidgetsBinding.instance.lifecycleState;
    if (_seekRepeatTimer != null ||
        (lifecycleState != null &&
            lifecycleState != AppLifecycleState.resumed) ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    final playback = widget.playback;
    final session = playback.sessionById(widget.session.id);
    if (session == null ||
        session.isDisposed ||
        session.currentTrackPath.isEmpty ||
        session.currentTrackPath != widget.session.currentTrackPath ||
        session.currentQueueIndex != widget.session.currentQueueIndex) {
      return;
    }
    final trackPath = session.currentTrackPath;
    final queueIndex = session.currentQueueIndex;
    final loadGeneration = session.loadGeneration;

    Future<void> repeatSeek() async {
      final duration = session.duration;
      final atBoundary = offset.isNegative
          ? session.position <= Duration.zero
          : duration != null &&
                duration > Duration.zero &&
                session.position >= duration;
      if (ModalRoute.isCurrentOf(context) == false ||
          !identical(playback.sessionById(session.id), session) ||
          session.isDisposed ||
          session.currentTrackPath != trackPath ||
          session.currentQueueIndex != queueIndex ||
          session.loadGeneration != loadGeneration ||
          atBoundary) {
        _stopSeekRepeat();
        return;
      }
      if (_repeatSeekInFlight) return;
      _repeatSeekInFlight = true;
      try {
        await playback.seekSessionByOffset(session.id, offset);
      } finally {
        _repeatSeekInFlight = false;
      }
    }

    _heldSeekOffset = offset;
    _seekRepeatTimer = Timer.periodic(
      _seekRepeatInterval,
      (_) => unawaited(repeatSeek()),
    );
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    unawaited(repeatSeek());
  }

  void _finishSeekRepeat(Duration offset) {
    if (_heldSeekOffset == offset) _stopSeekRepeat();
  }

  void _stopSeekRepeat() {
    _seekRepeatTimer?.cancel();
    _seekRepeatTimer = null;
    _heldSeekOffset = null;
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final playback = widget.playback;
    final isLandscape = widget.isLandscape;
    final transport = ref.watch(
      sessionDetailTransportProvider(session.id).select(
        (state) => (
          state?.showPauseIcon,
          state?.isPlaybackLoading,
          state == null ? null : state.playbackError != null,
        ),
      ),
    );
    final showPauseIcon = transport.$1 ?? session.playbackRequested;
    final isLoading = transport.$2 ?? session.isPlaybackLoading;
    final hasError = transport.$3 ?? (session.playbackError != null);
    final cs = Theme.of(context).colorScheme;
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final playPauseLabel = i18n.tr(
      hasError
          ? 'retry_playback'
          : showPauseIcon
          ? 'pause'
          : 'play',
    );
    final enabled = session.currentTrackPath.isNotEmpty;
    final primaryColor = cs.primary;
    final onPrimaryColor = cs.onPrimary;
    final hasPrevious = playback.hasSessionAdjacentTrack(
      session.id,
      forward: false,
    );
    final hasNext = playback.hasSessionAdjacentTrack(session.id, forward: true);
    final canNext = enabled && hasNext;

    final compactLandscape =
        isLandscape &&
        (widget.compactLandscape || MediaQuery.sizeOf(context).height < 520);
    final rowHeight = !isLandscape
        ? PrimaryPlaybackControls.portraitHeight
        : compactLandscape
        ? PrimaryPlaybackControls.compactLandscapeHeight
        : PrimaryPlaybackControls.landscapeHeight;
    final primaryRow = SizedBox(
      height: rowHeight,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final double skipIconSize;
          final double sideButtonSize;
          final double playIconSize;
          final double playButtonSize;
          if (widget.dock) {
            skipIconSize = 20;
            sideButtonSize =
                Theme.of(context).platform == TargetPlatform.android ? 44 : 32;
            playButtonSize =
                Theme.of(context).platform == TargetPlatform.android ? 44 : 36;
            playIconSize = 32;
          } else if (isLandscape) {
            final ultraTight = constraints.maxWidth < 216;
            final tight = compactLandscape || constraints.maxWidth < 290;
            skipIconSize = ultraTight
                ? 20.0
                : tight
                ? 24.0
                : 26.0;
            sideButtonSize =
                Theme.of(context).platform == TargetPlatform.android
                ? 44
                : ultraTight
                ? max(28.0, (constraints.maxWidth - 44) / 4)
                : tight
                ? 40
                : 44;
            playButtonSize = ultraTight
                ? 44.0
                : tight
                ? PrimaryPlaybackControls.compactLandscapeHeight
                : PrimaryPlaybackControls.landscapeHeight;
            playIconSize = ultraTight
                ? 32.0
                : tight
                ? 36.0
                : 42.0;
          } else {
            final metrics = _portraitPrimaryTransportMetrics(
              constraints.maxWidth,
            );
            skipIconSize = metrics.skipIconSize;
            sideButtonSize = metrics.sideButtonSize;
            playIconSize = metrics.playIconSize;
            playButtonSize = metrics.playButtonSize;
          }
          final sideBox = BoxConstraints.tightFor(
            width: sideButtonSize,
            height: sideButtonSize,
          );

          Widget seekButton(Duration offset) {
            final rewind = offset.isNegative;
            return PrimaryTransportButton(
              tooltip: i18n.tr(rewind ? 'rewind_5s' : 'forward_5s'),
              shortcut: rewind ? '←' : '→',
              constraints: sideBox,
              enabled: enabled,
              icon: rewind ? Icons.replay_5_rounded : Icons.forward_5_rounded,
              iconSize: skipIconSize * 0.85,
              nudgeX: rewind ? -4 : 4,
              onPressed: () => _seekOnce(offset),
              onHold: () => _startSeekRepeat(offset),
              onHoldEnd: () => _finishSeekRepeat(offset),
            );
          }

          final playColor = enabled
              ? onPrimaryColor
              : cs.onSurface.withValues(alpha: 0.35);
          final buttons = Row(
            mainAxisAlignment: isLandscape
                ? MainAxisAlignment.spaceBetween
                : MainAxisAlignment.spaceEvenly,
            children: [
              _PreviousTrackButton(
                tooltip: i18n.tr('previous_track'),
                shortcut: 'Ctrl + ←',
                constraints: sideBox,
                session: session,
                enabled: enabled,
                hasPrevious: hasPrevious,
                iconSize: skipIconSize,
                onPressed: () {
                  AppInteractionFeedback.trigger(
                    AppInteractionFeedbackType.selection,
                  );
                  playback.seekSessionToPrev(session.id);
                },
              ),
              if (!widget.dock) seekButton(_rewindOffset),
              Container(
                decoration: sessionDetailPlayButtonDecoration(
                  context,
                  primaryColor,
                  enabled: enabled,
                  compactShadow: widget.dock,
                  buttonSize: playButtonSize,
                ).copyWith(boxShadow: widget.flatPlayButton ? const [] : null),
                child: AppPlaybackTooltip(
                  message: playPauseLabel,
                  shortcut: 'Space',
                  child: IconButton(
                    key: const ValueKey('session_detail_play_pause_button'),
                    tooltip: playPauseLabel,
                    constraints: BoxConstraints.tightFor(
                      width: playButtonSize,
                      height: playButtonSize,
                    ),
                    padding: EdgeInsets.zero,
                    style: appTransportIconButtonStyle(
                      ButtonStyle(
                        shape: WidgetStatePropertyAll(
                          AppDesignTokens.of(
                            context,
                          ).iconButtonShapeFor(playButtonSize),
                        ),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ),
                    onPressed: enabled
                        ? () {
                            AppInteractionFeedback.trigger(
                              AppInteractionFeedbackType.confirmation,
                            );
                            playback.toggleSessionPlayPause(session.id);
                          }
                        : null,
                    iconSize: playIconSize,
                    icon: AppPlaybackIconTransition(
                      child: isLoading && !hasError
                          ? SizedBox(
                              key: const ValueKey('loading'),
                              width: playIconSize * 0.48,
                              height: playIconSize * 0.48,
                              child: RepaintBoundary(
                                child: CircularProgressIndicator(
                                  strokeWidth: 3,
                                  color: playColor,
                                ),
                              ),
                            )
                          : Icon(
                              hasError
                                  ? Icons.refresh_rounded
                                  : showPauseIcon
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              key: hasError
                                  ? const ValueKey('retry')
                                  : ValueKey(showPauseIcon),
                              size: playIconSize * 0.75,
                              color: playColor,
                            ),
                    ),
                  ),
                ),
              ),
              if (!widget.dock) seekButton(_forwardOffset),
              PrimaryTransportButton(
                tooltip: i18n.tr('next_track'),
                shortcut: 'Ctrl + →',
                constraints: sideBox,
                enabled: canNext,
                icon: Icons.skip_next_rounded,
                iconSize: skipIconSize,
                nudgeX: 4,
                onPressed: () {
                  AppInteractionFeedback.trigger(
                    AppInteractionFeedbackType.selection,
                  );
                  playback.seekSessionToNext(session.id);
                },
              ),
            ],
          );
          if (isLandscape &&
              Theme.of(context).platform == TargetPlatform.android &&
              constraints.maxWidth <
                  playButtonSize + sideButtonSize * (widget.dock ? 2 : 4)) {
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: buttons,
            );
          }
          return buttons;
        },
      ),
    );

    if (isLandscape) {
      return ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: _kPlaybackPrimaryControlsMaxWidth,
        ),
        child: primaryRow,
      );
    }

    return primaryRow;
  }
}

class _PlaybackSecondaryControls extends ConsumerStatefulWidget {
  const _PlaybackSecondaryControls({
    required this.session,
    required this.playback,
    required this.hasSiblings,
    required this.segmentPanelExpanded,
    required this.hasSubtitle,
    required this.subtitleEnabled,
    required this.subtitleGlobalEnabled,
    required this.isLandscape,
    this.transitionActive,
    required this.onShowTrackSwitcher,
    required this.onOpenFeatures,
    this.onToggleSubtitle,
    this.onToggleGlobalSubtitle,
    this.onShowSubtitleMenu,
    this.onShowWorkDetail,
  });

  final PlaybackSessionSnapshot session;
  final PlaybackFacade playback;
  final bool hasSiblings;
  final bool segmentPanelExpanded;
  final bool hasSubtitle;
  final bool subtitleEnabled;
  final bool subtitleGlobalEnabled;
  final bool isLandscape;
  final ValueListenable<bool>? transitionActive;
  final VoidCallback onShowTrackSwitcher;
  final VoidCallback onOpenFeatures;
  final VoidCallback? onToggleSubtitle;
  final VoidCallback? onToggleGlobalSubtitle;
  final VoidCallback? onShowSubtitleMenu;
  final VoidCallback? onShowWorkDetail;

  @override
  ConsumerState<_PlaybackSecondaryControls> createState() =>
      _PlaybackSecondaryControlsState();
}

class _PlaybackSecondaryControlsState
    extends ConsumerState<_PlaybackSecondaryControls> {
  static const _verticalBarExpandedPrefKey =
      'player_landscape_secondary_controls_expanded_v1';

  double get _currentVolume =>
      widget.playback.sessionById(widget.session.id)?.volume ??
      widget.session.volume;
  bool _volumeMode = false;
  late bool _verticalBarExpanded;
  bool _verticalBarUserToggled = false;
  bool _verticalBarHoverExpanded = false;
  Timer? _verticalBarHoverExit;
  final _volumePreview = ValueNotifier<double?>(null);

  @override
  void initState() {
    super.initState();
    final cached = AppPreferences.getBoolSync(_verticalBarExpandedPrefKey);
    _verticalBarExpanded = cached ?? true;
    if (widget.isLandscape && cached == null) {
      unawaited(_restoreVerticalBarExpanded());
    }
  }

  Future<void> _restoreVerticalBarExpanded() async {
    final persisted = await AppPreferences.getBool(_verticalBarExpandedPrefKey);
    if (!mounted || _verticalBarUserToggled) return;
    final next = persisted ?? true;
    if (next != _verticalBarExpanded) {
      setState(() => _verticalBarExpanded = next);
    }
  }

  void _toggleVerticalBarExpanded() {
    final next = !_verticalBarExpanded;
    _verticalBarUserToggled = true;
    _verticalBarHoverEnter?.cancel();
    _verticalBarHoverExit?.cancel();
    setState(() {
      _verticalBarExpanded = next;
      _verticalBarHoverExpanded = false;
    });
    unawaited(AppPreferences.setBool(_verticalBarExpandedPrefKey, next));
  }

  void _keepVerticalBarOpen(PointerEvent event) {
    if (event.kind == PointerDeviceKind.mouse) _verticalBarHoverExit?.cancel();
  }

  void _scheduleVerticalBarCollapse(PointerEvent event) {
    if (event.kind != PointerDeviceKind.mouse) return;
    _verticalBarHoverEnter?.cancel();
    if (!_verticalBarHoverExpanded) return;
    _verticalBarHoverExit?.cancel();
    _verticalBarHoverExit = Timer(const Duration(milliseconds: 220), () {
      if (mounted) setState(() => _verticalBarHoverExpanded = false);
    });
  }

  Timer? _verticalBarHoverEnter;

  Widget _buildVerticalBarTooltip(String message, Widget button) {
    if (!TooltipVisibility.of(context)) return button;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tooltipTheme = TooltipTheme.of(context);
    final desktop = theme.platform == TargetPlatform.windows;
    return RawTooltip(
      semanticsTooltip: message,
      hoverDelay: tooltipTheme.waitDuration ?? Duration.zero,
      triggerMode: tooltipTheme.triggerMode ?? TooltipTriggerMode.longPress,
      enableTapToDismiss: false,
      positionDelegate: (position) => Offset(
        max(
          0,
          position.target.dx -
              position.targetSize.width / 2 -
              position.tooltipSize.width -
              8,
        ),
        (position.target.dy - position.tooltipSize.height / 2).clamp(
          0.0,
          max(0.0, position.overlaySize.height - position.tooltipSize.height),
        ),
      ),
      tooltipBuilder: (context, animation) => MouseRegion(
        onEnter: _keepVerticalBarOpen,
        onExit: _scheduleVerticalBarCollapse,
        child: FadeTransition(
          opacity: animation,
          child: Container(
            constraints: BoxConstraints(minHeight: desktop ? 24 : 32),
            padding:
                tooltipTheme.padding ??
                EdgeInsets.symmetric(horizontal: desktop ? 8 : 16, vertical: 4),
            decoration:
                tooltipTheme.decoration ??
                BoxDecoration(
                  color: cs.inverseSurface.withValues(alpha: 0.92),
                  borderRadius: BorderRadius.circular(
                    AppDesignTokens.of(context).radiusMicro,
                  ),
                ),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(
                message,
                style:
                    tooltipTheme.textStyle ??
                    theme.textTheme.bodyMedium?.copyWith(
                      color: cs.onInverseSurface,
                      fontSize: desktop ? 12 : 14,
                    ),
              ),
            ),
          ),
        ),
      ),
      child: button,
    );
  }

  @override
  void dispose() {
    _verticalBarHoverEnter?.cancel();
    _verticalBarHoverExit?.cancel();
    final pendingVolume = _volumePreview.value;
    if (pendingVolume != null) {
      UiInteractionCoordinator.instance.cancelThrottledCommit(
        SessionVolumeControls.commitKey(widget.session.id),
      );
      AppInteractionFeedback.resetContinuous();
      unawaited(
        widget.playback.setSessionVolume(widget.session.id, pendingVolume),
      );
    }
    _volumePreview.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);

    ref.watch(
      sessionDetailTransportProvider(widget.session.id).select(
        (state) => state == null ? null : sessionVolumeIcon(state.volume),
      ),
    );

    final axis = widget.isLandscape ? Axis.vertical : Axis.horizontal;
    final verticalBarExpanded =
        _verticalBarExpanded || _verticalBarHoverExpanded;
    final tooltipBuilder = widget.isLandscape ? _buildVerticalBarTooltip : null;

    Widget buildButtonsBar() {
      final buttons = <Widget>[
        SessionLoopModeButton(
          session: widget.session,
          playback: widget.playback,
          axis: axis,
          tooltipBuilder: tooltipBuilder,
        ),
        _SecondaryControlButton(
          key: const ValueKey('session_volume_button_anchor'),
          axis: axis,
          icon: sessionVolumeIcon(_currentVolume),
          tooltip: i18n.tr('volume'),
          tooltipBuilder: tooltipBuilder,
          onPressed: () {
            setState(() => _volumeMode = true);
          },
        ),
        _SecondaryControlButton(
          key: const ValueKey('session_subtitle_menu_button'),
          axis: axis,
          icon: Icons.subtitles_rounded,
          tooltip: i18n.tr('subtitles'),
          tooltipBuilder: tooltipBuilder,
          active: widget.subtitleEnabled && widget.hasSubtitle,
          onPressed: widget.onShowSubtitleMenu,
        ),
        _SecondaryControlButton(
          axis: axis,
          icon: Icons.tune_rounded,
          tooltip: i18n.tr('audio_features'),
          tooltipBuilder: tooltipBuilder,
          active: widget.segmentPanelExpanded,
          onPressed: widget.onOpenFeatures,
        ),
        _SecondaryControlButton(
          axis: axis,
          icon: Icons.queue_music_rounded,
          tooltip: i18n.tr('switch_audio'),
          tooltipBuilder: tooltipBuilder,
          onPressed: widget.hasSiblings ? widget.onShowTrackSwitcher : null,
        ),
        _SecondaryControlButton(
          key: const ValueKey('session_work_detail_button'),
          axis: axis,
          icon: Icons.info_outline_rounded,
          tooltip: i18n.tr('audio_detail'),
          tooltipBuilder: tooltipBuilder,
          onPressed: widget.onShowWorkDetail,
        ),
      ];
      if (axis == Axis.vertical) {
        final verticalButtons = buttons.reversed;
        final disableAnimations = MediaQuery.disableAnimationsOf(context);
        final effects = AppInteractionEffects.of(context);
        final isWindows = Theme.of(context).platform == TargetPlatform.windows;
        return Padding(
          key: const ValueKey('playback_buttons_row'),
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: AnimatedSize(
                  duration: disableAnimations
                      ? Duration.zero
                      : isWindows
                      ? (verticalBarExpanded
                            ? effects.overlayEnterDuration
                            : effects.overlayExitDuration)
                      : kAppMotionStandard,
                  curve: isWindows
                      ? effects.overlayCurve
                      : (verticalBarExpanded
                            ? kAppSpringCurve
                            : Curves.easeOutCubic),
                  alignment: Alignment.bottomCenter,
                  child: verticalBarExpanded
                      ? SingleChildScrollView(
                          key: const ValueKey(
                            'playback_secondary_controls_vertical_scroll',
                          ),
                          physics: const ClampingScrollPhysics(),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final button in verticalButtons)
                                _buildSecondaryControlSlot(
                                  context,
                                  button,
                                  axis: Axis.vertical,
                                ),
                            ],
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ),
              _buildSecondaryControlSlot(
                context,
                MouseRegion(
                  onEnter: (event) {
                    if (event.kind == PointerDeviceKind.mouse &&
                        !verticalBarExpanded) {
                      _verticalBarHoverExit?.cancel();
                      _verticalBarHoverEnter?.cancel();
                      _verticalBarHoverEnter = Timer(
                        const Duration(milliseconds: 140),
                        () {
                          if (mounted &&
                              !_verticalBarExpanded &&
                              !_verticalBarHoverExpanded) {
                            setState(() => _verticalBarHoverExpanded = true);
                          }
                        },
                      );
                    }
                  },
                  onExit: (_) => _verticalBarHoverEnter?.cancel(),
                  child: _SecondaryControlButton(
                    buttonKey: const ValueKey(
                      'session_secondary_controls_toggle_button',
                    ),
                    axis: Axis.vertical,
                    icon: Icons.keyboard_arrow_down_rounded,
                    iconSize: 22,
                    iconTurns: verticalBarExpanded ? 0.0 : 0.5,
                    tooltipBuilder: _buildVerticalBarTooltip,
                    tooltip: _verticalBarExpanded
                        ? i18n.tr('collapse')
                        : i18n.tr('expand'),
                    onPressed: _toggleVerticalBarExpanded,
                  ),
                ),
                axis: Axis.vertical,
              ),
            ],
          ),
        );
      }
      return LayoutBuilder(
        key: const ValueKey('playback_buttons_row'),
        builder: (context, constraints) => HorizontalEdgeFadeScroll(
          builder: (scrollController) => SingleChildScrollView(
            key: const ValueKey(
              'playback_secondary_controls_horizontal_scroll',
            ),
            controller: scrollController,
            scrollDirection: Axis.horizontal,
            physics: const ClampingScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: max(0.0, constraints.maxWidth - 6),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (final button in buttons)
                    _buildSecondaryControlSlot(context, button),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final capsule = LayoutBuilder(
      builder: (context, constraints) {
        final inset =
            axis == Axis.horizontal && constraints.maxWidth.isFinite
            ? _portraitPrimaryTransportMetrics(constraints.maxWidth).outerInset
            : 0.0;
        final targetWidth =
            axis == Axis.horizontal && constraints.maxWidth.isFinite
            ? max(0.0, constraints.maxWidth - inset * 2)
            : playbackSecondaryControlsWidth;
        final innerWidth = max(0.0, targetWidth - 6);
        final slotGap = axis == Axis.horizontal
            ? max(0.0, (innerWidth - 6 * playbackSecondaryControlButtonWidth) / 5)
            : 0.0;
        final surface = PlaybackSecondaryControlSurface(
          axis: axis,
          transitionActive: widget.transitionActive,
          child: AppInteractionEffects.of(context).buildControlPanelTransition(
            _volumeMode
                ? SizedBox(
                    key: const ValueKey('secondary_volume_mode'),
                    height: axis == Axis.vertical
                        ? playbackSecondaryControlsVerticalHeight
                        : null,
                    child: SessionVolumeControls(
                      session: widget.session,
                      playback: widget.playback,
                      volumePreview: _volumePreview,
                      axis: axis,
                      slotGap: slotGap,
                      tooltipBuilder: tooltipBuilder,
                      onBack: () => setState(() => _volumeMode = false),
                    ),
                  )
                : buildButtonsBar(),
            disableAnimations: MediaQuery.disableAnimationsOf(context),
          ),
        );

        if (axis == Axis.vertical) {
          return SizedBox(
            key: const ValueKey('playback_secondary_controls'),
            width: PlaybackSecondaryControlSurface.height,
            child: MouseRegion(
              onEnter: _keepVerticalBarOpen,
              onExit: _scheduleVerticalBarCollapse,
              child: ScrollConfiguration(
                behavior: ScrollConfiguration.of(
                  context,
                ).copyWith(scrollbars: false),
                child: surface,
              ),
            ),
          );
        }

        return Padding(
          padding: EdgeInsets.only(
            top: TransportPlaybackControlPanel._portraitSecondaryTopPadding,
            left: inset,
            right: inset,
          ),
          child: SizedBox(
            key: const ValueKey('playback_secondary_controls'),
            width: targetWidth,
            child: surface,
          ),
        );
      },
    );
    return capsule;
  }
}

class PlaybackSecondaryControlSurface extends StatelessWidget {
  static const height = 46.0;

  const PlaybackSecondaryControlSurface({
    super.key,
    required this.child,
    this.axis = Axis.horizontal,
    this.transitionActive,
  });

  final Widget child;
  final Axis axis;
  final ValueListenable<bool>? transitionActive;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final background = theme.brightness == Brightness.dark
        ? cs.surfaceBright
        : cs.surfaceContainerHigh;
    final glassEnabled = tokens.barGlassEnabled;
    final borderRadius = BorderRadius.circular(
      tokens.secondaryControlBarRadius(height),
    );
    final borderedChild = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        border: Border.all(
          color: appOverlayBorderColor(cs, tokens, elevated: true),
          width: 0.75,
        ),
      ),
      child: child,
    );
    Widget buildSurface(bool enableBlur) => AppGlassSurface(
      enabled: enableBlur,
      backgroundColor: enableBlur
          ? background.withValues(alpha: background.a * 0.9)
          : background,
      borderRadius: borderRadius,
      child: borderedChild,
    );
    final transition = transitionActive;
    final surface = glassEnabled && transition != null
        ? ValueListenableBuilder<bool>(
            valueListenable: transition,
            builder: (context, isTransitioning, _) =>
                buildSurface(!isTransitioning),
          )
        : buildSurface(glassEnabled);
    return axis == Axis.horizontal
        ? SizedBox(height: height, child: surface)
        : SizedBox(width: height, child: surface);
  }
}

class SessionVolumeControls extends ConsumerStatefulWidget {
  const SessionVolumeControls({
    super.key,
    required this.session,
    required this.playback,
    required this.volumePreview,
    this.axis = Axis.horizontal,
    this.slotGap = 0,
    this.tooltipBuilder,
    this.onBack,
    this.onInteractionStart,
    this.onInteractionEnd,
    this.onOperationFailure,
  });

  final PlaybackSessionSnapshot session;
  final PlaybackFacade playback;
  final ValueNotifier<double?> volumePreview;
  final Axis axis;
  final double slotGap;
  final Widget Function(String message, Widget button)? tooltipBuilder;
  final VoidCallback? onBack;
  final VoidCallback? onInteractionStart;
  final VoidCallback? onInteractionEnd;
  final VoidCallback? onOperationFailure;

  static String commitKey(String sessionId) => 'session_volume:$sessionId';

  @override
  ConsumerState<SessionVolumeControls> createState() =>
      _SessionVolumeControlsState();
}

class _SessionVolumeControlsState extends ConsumerState<SessionVolumeControls> {
  final _hoverPercent = ValueNotifier<int?>(null);

  String get _sessionId => widget.session.id;

  double get _currentVolume =>
      widget.volumePreview.value ??
      widget.playback.sessionById(_sessionId)?.volume ??
      widget.session.volume;

  @override
  void dispose() {
    _hoverPercent.dispose();
    super.dispose();
  }

  void _handleVolumeChange(double displayValue) {
    final gain = sessionVolumeGainFromDisplayValue(displayValue);
    widget.volumePreview.value = gain;
    AppInteractionFeedback.continuous((displayValue * 100).round());
    final playback = widget.playback;
    final sessionId = _sessionId;
    UiInteractionCoordinator.instance.scheduleThrottledCommit(
      key: SessionVolumeControls.commitKey(sessionId),
      commit: () => playback.setSessionVolume(sessionId, gain, persist: false),
    );
  }

  void _handleVolumeChangeEnd(double displayValue) {
    UiInteractionCoordinator.instance.cancelThrottledCommit(
      SessionVolumeControls.commitKey(_sessionId),
    );
    widget.volumePreview.value = null;
    AppInteractionFeedback.resetContinuous();
    widget.onInteractionEnd?.call();
    unawaited(_commitVolume(sessionVolumeGainFromDisplayValue(displayValue)));
  }

  Future<void> _commitVolume(double gain) async {
    final ok = await widget.playback.setSessionVolume(_sessionId, gain);
    if (!ok && mounted) widget.onOperationFailure?.call();
  }

  Future<void> _showVolumeInput() async {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final sessionId = _sessionId;
    final queueColor = widget.session.playbackQueue?.colorValue;
    final initialVolume = sessionVolumeDisplayValueFromGain(_currentVolume);
    widget.onInteractionStart?.call();
    try {
      final percent = await showAppTextInputPanel<int>(
        context: context,
        header: AppEditPanelHeader(
          icon: Icons.volume_up_rounded,
          title: i18n.tr('volume'),
          accentColor: queueColor == null
              ? null
              : appReadableAccentColor(
                  Color(queueColor),
                  appFloatingSurfaceColor(Theme.of(context).colorScheme),
                ),
        ),
        surfaceKey: const ValueKey('session_volume_input_surface'),
        inputKey: const ValueKey('session_volume_input'),
        initialValue: '${(initialVolume * 100).round()}',
        keyboardType: TextInputType.number,
        decoration: InputDecoration(hintText: i18n.tr('volume_range_hint')),
        invalidMessage:
            '${i18n.tr('network_invalid_value')} (${i18n.tr('volume_range_hint')}%)',
        cancelLabel: i18n.tr('cancel'),
        submitLabel: i18n.tr('confirm'),
        parse: (text) {
          final value = int.tryParse(text.trim());
          if (value == null ||
              value < 0 ||
              value > sessionVolumeDisplayMaximumPercent) {
            return null;
          }
          return value;
        },
      );
      if (!mounted || _sessionId != sessionId || percent == null) return;
      await _commitVolume(sessionVolumeGainFromDisplayValue(percent / 100));
    } finally {
      if (mounted) widget.onInteractionEnd?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(
      sessionDetailTransportProvider(
        _sessionId,
      ).select((state) => state?.volume),
    );
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return ValueListenableBuilder<double?>(
      valueListenable: widget.volumePreview,
      builder: (context, _, _) {
        final gain = _currentVolume;
        final displayVolume = sessionVolumeDisplayValueFromGain(gain);
        final isBoosted = gain > 1;
        final warningColor = AppDesignTokens.of(context).warning;
        final labelStyle = theme.textTheme.labelSmall?.copyWith(
          fontFeatures: const [FontFeature.tabularFigures()],
          fontWeight: FontWeight.w700,
          fontSize: 11,
          color: isBoosted ? warningColor : null,
          decoration: TextDecoration.underline,
          decorationColor: (isBoosted ? warningColor : cs.onSurface).withValues(
            alpha: 0.3,
          ),
        );
        final isVertical = widget.axis == Axis.vertical;
        final percentLabel = FittedBox(
          fit: BoxFit.scaleDown,
          alignment: isVertical ? Alignment.center : Alignment.centerRight,
          child: ValueListenableBuilder<int?>(
            valueListenable: _hoverPercent,
            builder: (context, hoverPercent, _) => Text(
              '${hoverPercent ?? (displayVolume * 100).round()}%',
              style: labelStyle,
            ),
          ),
        );
        final percentButton = AppEntryInkWell(
          key: const ValueKey('session_volume_percent_text'),
          borderRadius: BorderRadius.circular(
            AppDesignTokens.of(context).radiusSmall,
          ),
          onTap: _showVolumeInput,
          child: isVertical
              ? SizedBox.square(
                  dimension: playbackSecondaryControlButtonHeight,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: percentLabel,
                    ),
                  ),
                )
              : ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: playbackSecondaryControlButtonHeight,
                  ),
                  child: Center(
                    widthFactor: 1,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: SizedBox(
                        // Keep the track width stable as the preview gains digits.
                        width: MediaQuery.textScalerOf(context).scale(30),
                        child: percentLabel,
                      ),
                    ),
                  ),
                ),
        );
        final slider = Expanded(
          child: SliderTheme(
            data: sessionDetailVolumeSliderTheme(context, isBoosted: isBoosted),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final trackSpan =
                    (isVertical
                        ? constraints.maxHeight
                        : constraints.maxWidth) -
                    2 * sessionDetailVolumeTrackInset;
                final isRtl = Directionality.of(context) == TextDirection.rtl;

                void previewVolume(Offset localPosition) {
                  if (widget.volumePreview.value != null || trackSpan <= 0) {
                    return;
                  }
                  final coord = isVertical
                      ? localPosition.dy
                      : localPosition.dx;
                  final raw =
                      ((coord - sessionDetailVolumeTrackInset) / trackSpan)
                          .clamp(0.0, 1.0);
                  final ratio = isVertical || isRtl ? 1.0 - raw : raw;
                  _hoverPercent.value =
                      (ratio * sessionVolumeDisplayMaximumPercent).round();
                }

                Widget sliderWidget = Slider(
                  key: const ValueKey('session_volume_slider'),
                  semanticFormatterCallback: (value) =>
                      '${(value * 100).round()}%',
                  value: displayVolume,
                  max: sessionVolumeDisplayMaximum,
                  onChangeStart: (_) {
                    _hoverPercent.value = null;
                    widget.onInteractionStart?.call();
                  },
                  onChanged: _handleVolumeChange,
                  onChangeEnd: _handleVolumeChangeEnd,
                );
                if (isVertical) {
                  sliderWidget = RotatedBox(
                    quarterTurns: 3,
                    child: sliderWidget,
                  );
                }
                return MouseRegion(
                  onEnter: (event) => previewVolume(event.localPosition),
                  onHover: (event) => previewVolume(event.localPosition),
                  onExit: (_) => _hoverPercent.value = null,
                  child: sliderWidget,
                );
              },
            ),
          ),
        );
        final muteSlot = _buildSecondaryControlSlot(
          context,
          _SecondaryControlButton(
            buttonKey: const ValueKey('session_volume_mute_button'),
            axis: widget.axis,
            icon: sessionVolumeIcon(gain),
            tooltip: gain <= 0.001 ? i18n.tr('unmute') : i18n.tr('mute'),
            tooltipBuilder: widget.tooltipBuilder,
            foregroundColor: isBoosted ? warningColor : null,
            onPressed: () async {
              final ok = await widget.playback.toggleSessionMute(_sessionId);
              if (!ok && mounted) widget.onOperationFailure?.call();
            },
          ),
          axis: widget.axis,
        );
        final backSlot = widget.onBack == null
            ? null
            : _buildSecondaryControlSlot(
                context,
                _SecondaryControlButton(
                  buttonKey: const ValueKey('session_volume_exit_button'),
                  axis: widget.axis,
                  icon: Icons.arrow_back_rounded,
                  tooltip: i18n.tr('back'),
                  tooltipBuilder: widget.tooltipBuilder,
                  onPressed: widget.onBack!,
                ),
                axis: widget.axis,
              );
        return Padding(
          key: const ValueKey('playback_volume_controls_row'),
          padding: isVertical
              ? const EdgeInsets.symmetric(vertical: 3)
              : const EdgeInsets.symmetric(horizontal: 3),
          child: isVertical
              ? LayoutBuilder(
                  builder: (context, constraints) {
                    final tight =
                        constraints.maxHeight.isFinite &&
                        constraints.maxHeight < 180;
                    final ultraTight =
                        constraints.maxHeight.isFinite &&
                        constraints.maxHeight < 130;
                    final compactPercent = tight
                        ? AppEntryInkWell(
                            key: const ValueKey('session_volume_percent_text'),
                            borderRadius: BorderRadius.circular(
                              AppDesignTokens.of(context).radiusSmall,
                            ),
                            onTap: _showVolumeInput,
                            child: SizedBox(
                              width: playbackSecondaryControlButtonHeight,
                              height: 26,
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                  ),
                                  child: percentLabel,
                                ),
                              ),
                            ),
                          )
                        : percentButton;
                    return Flex(
                      direction: Axis.vertical,
                      children: [
                        if (!ultraTight) compactPercent,
                        slider,
                        if (!tight || backSlot == null) muteSlot,
                        ?backSlot,
                      ],
                    );
                  },
                )
              : Flex(
                  direction: Axis.horizontal,
                  children: [
                    ?backSlot,
                    if (backSlot != null && widget.slotGap > 0)
                      SizedBox(width: widget.slotGap),
                    muteSlot,
                    slider,
                    percentButton,
                  ],
                ),
        );
      },
    );
  }
}

class PrimaryTransportButton extends StatefulWidget {
  const PrimaryTransportButton({
    super.key,
    required this.constraints,
    required this.enabled,
    required this.icon,
    required this.iconSize,
    required this.onPressed,
    this.onHold,
    this.onHoldEnd,
    this.tooltip,
    this.shortcut,
    this.nudgeX = 0,
  });

  final BoxConstraints constraints;
  final bool enabled;
  final IconData icon;
  final double iconSize;
  final VoidCallback onPressed;
  final VoidCallback? onHold;
  final VoidCallback? onHoldEnd;
  final String? tooltip;
  final String? shortcut;
  final double nudgeX;

  @override
  State<PrimaryTransportButton> createState() => _PrimaryTransportButtonState();
}

class _PrimaryTransportButtonState extends State<PrimaryTransportButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _nudgeController;
  late Animation<double> _nudgeOffset;
  int? _pressedPointer;

  @override
  void initState() {
    super.initState();
    _nudgeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    );
    _rebuildNudgeAnimation();
  }

  @override
  void didUpdateWidget(covariant PrimaryTransportButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.nudgeX != widget.nudgeX) {
      _rebuildNudgeAnimation();
    }
    if (!widget.enabled && oldWidget.enabled) {
      _nudgeController.reset();
      _pressedPointer = null;
    }
  }

  @override
  void dispose() {
    _nudgeController.dispose();
    super.dispose();
  }

  void _rebuildNudgeAnimation() {
    if (widget.nudgeX == 0) {
      _nudgeOffset = const AlwaysStoppedAnimation<double>(0);
      return;
    }
    _nudgeOffset = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 0,
          end: widget.nudgeX,
        ).chain(CurveTween(curve: Curves.easeOutCubic)),
        weight: 35,
      ),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: widget.nudgeX,
          end: 0,
        ).chain(CurveTween(curve: kAppSpringBackCurve)),
        weight: 65,
      ),
    ]).animate(_nudgeController);
  }

  void _handlePressed() {
    if (widget.nudgeX != 0 &&
        AppInteractionEffects.of(context).animateDecorativeScale &&
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled) {
      _nudgeController.forward(from: 0);
    }
    widget.onPressed();
  }

  void _finishPointer(PointerEvent event) {
    if (event.pointer != _pressedPointer) return;
    _pressedPointer = null;
    widget.onHoldEnd?.call();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final iconColor = sessionDetailForeground(
      cs,
      SessionDetailForegroundLevel.strong,
    );
    final plateColor = isDark
        ? cs.surfaceContainerHighest.withValues(
            alpha: widget.enabled ? 0.35 : 0.15,
          )
        : cs.surfaceContainerHighest.withValues(
            alpha: widget.enabled ? 0.50 : 0.20,
          );

    final iconWidget = Icon(widget.icon, size: widget.iconSize);
    final tokens = AppDesignTokens.of(context);
    final buttonSize = max(
      widget.constraints.maxWidth.isFinite ? widget.constraints.maxWidth : 44.0,
      widget.constraints.maxHeight.isFinite
          ? widget.constraints.maxHeight
          : 44.0,
    );
    final cornerRadius = tokens.iconButtonRadiusFor(buttonSize);
    final buttonShape = tokens.iconButtonShapeFor(buttonSize);

    final button = AppPlaybackTooltip(
      message: widget.tooltip,
      shortcut: widget.shortcut,
      child: Container(
        constraints: widget.constraints,
        decoration: BoxDecoration(
          shape: cornerRadius == null ? BoxShape.circle : BoxShape.rectangle,
          borderRadius: cornerRadius == null
              ? null
              : BorderRadius.circular(cornerRadius),
          color: plateColor,
        ),
        child: IconButton(
          tooltip: widget.tooltip,
          constraints: widget.constraints,
          padding: EdgeInsets.zero,
          style: appTransportIconButtonStyle(
            playbackIconColors(
              foregroundColor: iconColor,
              disabledForegroundColor: iconColor.withValues(alpha: 0.35),
            ).copyWith(
              shape: WidgetStatePropertyAll(buttonShape),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
          onPressed: widget.enabled ? _handlePressed : null,
          onLongPress: widget.enabled && widget.onHold != null
              ? () {
                  // Semantics can invoke long press without a pointer release.
                  if (_pressedPointer == null) {
                    _handlePressed();
                  } else {
                    widget.onHold!();
                  }
                }
              : null,
          icon:
              widget.nudgeX == 0 ||
                  !AppInteractionEffects.of(context).animateDecorativeScale
              ? iconWidget
              : AnimatedBuilder(
                  animation: _nudgeController,
                  child: iconWidget,
                  builder: (context, child) {
                    final dx = _nudgeOffset.value;
                    if (dx == 0) return child!;
                    return Transform.translate(
                      offset: Offset(dx, 0),
                      child: child,
                    );
                  },
                ),
        ),
      ),
    );
    if (!widget.enabled || widget.onHold == null) return button;
    return Listener(
      onPointerDown: (event) {
        if (event.buttons == kPrimaryButton) _pressedPointer ??= event.pointer;
      },
      onPointerMove: (event) {
        if ((event.buttons & kPrimaryButton) == 0) _finishPointer(event);
      },
      onPointerUp: _finishPointer,
      onPointerCancel: _finishPointer,
      child: button,
    );
  }
}

Widget _buildSecondaryControlSlot(
  BuildContext context,
  Widget child, {
  Axis axis = Axis.horizontal,
}) => SizedBox(
  width: axis == Axis.horizontal
      ? playbackSecondaryControlButtonWidth
      : playbackSecondaryControlButtonHeight,
  height: playbackSecondaryControlButtonHeight,
  child: ClipPath(
    clipper: ShapeBorderClipper(
      shape: axis == Axis.horizontal
          ? AppDesignTokens.of(context).buttonShape
          : AppDesignTokens.of(context).iconButtonShape,
    ),
    child: child,
  ),
);

class _SecondaryControlButton extends StatelessWidget {
  const _SecondaryControlButton({
    super.key,
    this.buttonKey,
    this.axis = Axis.horizontal,
    required this.icon,
    this.iconSize = 20,
    this.iconTurns,
    required this.tooltip,
    this.tooltipBuilder,
    this.active = false,
    this.foregroundColor,
    this.onPressed,
  });

  final Key? buttonKey;
  final Axis axis;
  final IconData icon;
  final double iconSize;
  final double? iconTurns;
  final String tooltip;
  final Widget Function(String message, Widget button)? tooltipBuilder;
  final bool active;
  final Color? foregroundColor;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final iconWidget = iconTurns == null
        ? AppPlaybackIconTransition(
            beginScale: 0.72,
            child: Icon(icon, key: ValueKey(icon), size: iconSize),
          )
        : AnimatedRotation(
            turns: iconTurns!,
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : kAppMotionStandard,
            curve: kAppSpringCurve,
            child: Icon(icon, size: iconSize),
          );
    final button = IconButton(
      key: buttonKey,
      constraints: playbackSecondaryControlButtonConstraintsForAxis(axis),
      padding: EdgeInsets.zero,
      tooltip: tooltipBuilder == null ? tooltip : null,
      style: playbackSecondaryControlButtonStyle(
        tokens: AppDesignTokens.of(context),
        axis: axis,
        backgroundColor: active
            ? cs.primaryContainer.withValues(alpha: 0.65)
            : Colors.transparent,
        foregroundColor: active
            ? cs.onPrimaryContainer
            : foregroundColor ??
                  sessionDetailForeground(
                    cs,
                    SessionDetailForegroundLevel.muted,
                  ),
        disabledForegroundColor: cs.onSurface.withValues(alpha: 0.35),
      ),
      onPressed: onPressed != null
          ? () {
              AppInteractionFeedback.trigger(
                AppInteractionFeedbackType.selection,
              );
              onPressed!();
            }
          : null,
      icon: iconWidget,
    );
    return tooltipBuilder?.call(tooltip, button) ?? button;
  }
}

class _PreviousTrackButton extends StatefulWidget {
  const _PreviousTrackButton({
    required this.tooltip,
    this.shortcut,
    required this.constraints,
    required this.session,
    required this.enabled,
    required this.hasPrevious,
    required this.iconSize,
    required this.onPressed,
  });

  final String tooltip;
  final String? shortcut;
  final BoxConstraints constraints;
  final PlaybackSessionSnapshot session;
  final bool enabled;
  final bool hasPrevious;
  final double iconSize;
  final VoidCallback onPressed;

  @override
  State<_PreviousTrackButton> createState() => _PreviousTrackButtonState();
}

class _PreviousTrackButtonState extends State<_PreviousTrackButton> {
  StreamSubscription<bool>? _positionSub;
  bool _pastRestartThreshold = false;

  bool get _needsThresholdWatch => widget.enabled && !widget.hasPrevious;

  @override
  void initState() {
    super.initState();
    _pastRestartThreshold = widget.session.position.inSeconds > 3;
    _syncSubscription();
  }

  @override
  void didUpdateWidget(covariant _PreviousTrackButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextThreshold = widget.session.position.inSeconds > 3;
    if (widget.session.id != oldWidget.session.id ||
        widget.session.currentTrackPath != oldWidget.session.currentTrackPath ||
        widget.session.positionStream != oldWidget.session.positionStream ||
        _needsThresholdWatch != (oldWidget.enabled && !oldWidget.hasPrevious)) {
      _pastRestartThreshold = nextThreshold;
      _syncSubscription();
    } else if (_pastRestartThreshold != nextThreshold) {
      _pastRestartThreshold = nextThreshold;
    }
  }

  void _syncSubscription() {
    unawaited(_positionSub?.cancel());
    _positionSub = null;
    if (!_needsThresholdWatch) return;
    _positionSub = widget.session.positionStream
        .map((position) => position.inSeconds > 3)
        .distinct()
        .listen((past) {
          if (past != _pastRestartThreshold && mounted) {
            setState(() => _pastRestartThreshold = past);
          }
        });
  }

  @override
  void dispose() {
    unawaited(_positionSub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PrimaryTransportButton(
      tooltip: widget.tooltip,
      shortcut: widget.shortcut,
      constraints: widget.constraints,
      enabled: widget.enabled && (widget.hasPrevious || _pastRestartThreshold),
      icon: Icons.skip_previous_rounded,
      iconSize: widget.iconSize,
      nudgeX: -4,
      onPressed: widget.onPressed,
    );
  }
}
