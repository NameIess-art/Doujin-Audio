import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/state/app_runtime_providers.dart';
import '../../../core/media/time_text_formatters.dart';
import '../../../core/platform/power_platform_gateway.dart';
import '../../../core/platform/video_display_platform_gateway.dart';
import '../../../core/ui/app_design_tokens.dart';
import '../../../core/ui/app_styles.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/confirm_action_dialog.dart';
import '../../../core/widgets/target_countdown_builder.dart';
import '../application/playback_session.dart';
import '../domain/playback_mode.dart';
import 'playback_providers.dart';
import 'playlist/playlist_subtitle_panel.dart';

/// Low-blue-light warm amber foreground designed for dark bedroom viewing.
const Color _bedtimeWarmForeground = Color(0xFFFFE6C4);

class BedtimeCanvasPage extends ConsumerStatefulWidget {
  const BedtimeCanvasPage({super.key});

  static bool isCanvasActive = false;
  static Duration idleDimDelay = const Duration(seconds: 15);

  static Future<void> open(BuildContext context) {
    final container = ProviderScope.containerOf(context, listen: false);
    final highContrast =
        AppDesignTokens.of(context).highContrast ||
        MediaQuery.highContrastOf(context);
    final baseTheme = container
        .read(themeProviderInstanceProvider)
        .darkThemeFor(
          highContrast: highContrast,
          locale: Localizations.maybeLocaleOf(context),
        );
    final bedtimeTheme = baseTheme.copyWith(
      scaffoldBackgroundColor: Colors.black,
      colorScheme: baseTheme.colorScheme.copyWith(
        surface: Colors.black,
        primary: _bedtimeWarmForeground,
        onPrimary: const Color(0xFF1A140C),
      ),
    );
    return Navigator.of(context, rootNavigator: true).push(
      buildBedtimeCanvasRoute(
        context: context,
        child: Theme(data: bedtimeTheme, child: const BedtimeCanvasPage()),
      ),
    );
  }

  @override
  ConsumerState<BedtimeCanvasPage> createState() => _BedtimeCanvasPageState();
}

class _BedtimeCanvasPageState extends ConsumerState<BedtimeCanvasPage>
    with TickerProviderStateMixin {
  late final PowerPlatformGateway _powerGateway;
  late final VideoDisplayPlatformGateway _displayGateway;
  late final AnimationController _breathingController;
  late final CurvedAnimation _breathingCurve;
  late Animation<double> _breathingAnimation;
  late final AnimationController _holdExitController;

  static const double _moveCancelThreshold = 24.0;
  static const double _holdVisibleThreshold = 0.20;

  Timer? _idleDimTimer;
  Timer? _feedbackTimer;
  Timer? _backHintTimer;
  final ValueNotifier<IconData?> _feedbackIcon = ValueNotifier<IconData?>(null);
  bool _isIdleDimmed = false;
  bool _showBackBlockedHint = false;
  bool _showSubtitlePreview = false;
  int? _activePointerId;
  Offset? _touchPosition;
  Offset? _touchStartPosition;
  final Set<String> _targetSessionIds = <String>{};
  String? _brightnessToken;
  bool _disposed = false;
  bool? _disableAnimations;
  bool? _highContrast;

  @override
  void initState() {
    super.initState();
    BedtimeCanvasPage.isCanvasActive = true;
    FocusManager.instance.addEarlyKeyEventHandler(_handleExitKey);
    _powerGateway = ref.read(powerPlatformGatewayProvider);
    _displayGateway = ref.read(videoDisplayPlatformGatewayProvider);
    unawaited(_powerGateway.setKeepScreenOn(true));
    unawaited(_initBrightness());

    final playback = ref.read(playbackFacadeProvider);
    final playing = playback.sessions.values
        .where((s) => s.effectivePlaying)
        .map((s) => s.id)
        .toSet();
    if (playing.isNotEmpty) {
      _targetSessionIds.addAll(playing);
    } else {
      final withLastPlayed =
          playback.sessions.values.where((s) => s.lastPlayedAt != null).toList()
            ..sort((a, b) => b.lastPlayedAt!.compareTo(a.lastPlayedAt!));
      if (withLastPlayed.isNotEmpty) {
        _targetSessionIds.add(withLastPlayed.first.id);
      } else if (playback.aggregateState.focusedSessionId != null &&
          playback.sessions.containsKey(
            playback.aggregateState.focusedSessionId,
          )) {
        _targetSessionIds.add(playback.aggregateState.focusedSessionId!);
      } else if (playback.activeSessions.isNotEmpty) {
        _targetSessionIds.add(playback.activeSessions.first.id);
      }
    }

    _breathingController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 4500),
    );

    _breathingCurve = CurvedAnimation(
      parent: _breathingController,
      curve: Curves.easeInOutSine,
    );
    _breathingAnimation = Tween<double>(
      begin: 0.22,
      end: 0.44,
    ).animate(_breathingCurve);

    _holdExitController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2000),
      reverseDuration: kAppMotionFast,
      // This duration measures a deliberate hold, rather than decorative motion.
      animationBehavior: AnimationBehavior.preserve,
    );

    _holdExitController.addListener(_handleHoldExitTick);
    _holdExitController.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        unawaited(
          AppInteractionFeedback.trigger(
            AppInteractionFeedbackType.confirmation,
          ),
        );
        if (mounted) {
          Navigator.of(context).pop();
        }
      } else if (status == AnimationStatus.dismissed &&
          _activePointerId == null) {
        _touchPosition = null;
        _holdEngageHapticFired = false;
      }
    });
  }

  bool _holdEngageHapticFired = false;

  void _handleHoldExitTick() {
    if (!_holdEngageHapticFired &&
        _activePointerId != null &&
        _holdExitController.value > _holdVisibleThreshold) {
      _holdEngageHapticFired = true;
      unawaited(
        AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
      );
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final highContrast =
        AppDesignTokens.of(context).highContrast ||
        MediaQuery.highContrastOf(context);
    if (_highContrast != highContrast) {
      _highContrast = highContrast;
      _breathingAnimation = Tween<double>(
        begin: highContrast ? 0.38 : 0.22,
        end: highContrast ? 0.64 : 0.44,
      ).animate(_breathingCurve);
    }
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (_disableAnimations == disableAnimations) return;
    final firstAppearance = _disableAnimations == null;
    _disableAnimations = disableAnimations;
    if (disableAnimations) {
      _breathingController.value = 0;
    } else if (firstAppearance || _idleDimTimer?.isActive == true) {
      _breathingController.repeat(reverse: true);
    }
    if (firstAppearance) _resetIdleDimTimer();
  }

  @override
  void dispose() {
    _disposed = true;
    BedtimeCanvasPage.isCanvasActive = false;
    FocusManager.instance.removeEarlyKeyEventHandler(_handleExitKey);
    _idleDimTimer?.cancel();
    _feedbackTimer?.cancel();
    _backHintTimer?.cancel();
    _breathingCurve.dispose();
    _breathingController.dispose();
    _holdExitController.dispose();
    _feedbackIcon.dispose();
    if (_brightnessToken != null) {
      final token = _brightnessToken!;
      _brightnessToken = null;
      unawaited(_displayGateway.endBrightnessControl(token));
    }
    unawaited(_powerGateway.setKeepScreenOn(false));
    super.dispose();
  }

  Future<void> _initBrightness() async {
    try {
      final result = await _displayGateway.beginBrightnessControl();
      final lease = result.valueOrNull;
      if (lease != null) {
        if (_disposed) {
          unawaited(_displayGateway.endBrightnessControl(lease.token));
        } else {
          _brightnessToken = lease.token;
          await _displayGateway.setBrightness(lease.token, 0.01);
        }
      }
    } catch (_) {
      // Gracefully handle platform channel errors/unsupported platforms
    }
  }

  void _onUserInteraction() {
    if (_isIdleDimmed && mounted) {
      setState(() => _isIdleDimmed = false);
    } else {
      _isIdleDimmed = false;
    }
    if (_disableAnimations == true) {
      _breathingController.value = 0;
    } else if (_idleDimTimer?.isActive != true) {
      _breathingController.repeat(reverse: true);
    }
    _resetIdleDimTimer();
  }

  void _resetIdleDimTimer() {
    _idleDimTimer?.cancel();
    _idleDimTimer = Timer(BedtimeCanvasPage.idleDimDelay, () {
      if (mounted && !_disposed) {
        if (!_isIdleDimmed) {
          setState(() => _isIdleDimmed = true);
        }
        if (_disableAnimations == true) {
          _breathingController.value = 0;
        } else {
          _breathingController.animateTo(
            0.0,
            duration: const Duration(milliseconds: 1200),
            curve: Curves.easeOut,
          );
        }
      }
    });
  }

  KeyEventResult _handleExitKey(KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }
    unawaited(_confirmExit());
    return KeyEventResult.handled;
  }

  Future<void> _confirmExit() async {
    if (ModalRoute.isCurrentOf(context) != true) return;
    _cancelHoldExit();
    _onUserInteraction();
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final confirmed = await showConfirmActionDialog(
      context: context,
      title: i18n.tr('sleep_mode'),
      message: i18n.tr('bedtime_exit_confirm'),
      cancelLabel: i18n.tr('cancel'),
      confirmLabel: i18n.tr('bedtime_exit'),
      icon: Icons.bedtime_rounded,
      isDestructive: false,
    );
    if (confirmed && mounted && ModalRoute.isCurrentOf(context) == true) {
      Navigator.of(context).pop();
    }
  }

  void _handleBlockedBack() {
    _onUserInteraction();
    _backHintTimer?.cancel();
    if (mounted) {
      setState(() => _showBackBlockedHint = true);
    }
    _backHintTimer = Timer(const Duration(milliseconds: 2400), () {
      if (mounted && !_disposed) {
        setState(() => _showBackBlockedHint = false);
      }
    });
  }

  void _showFeedback({required IconData icon}) {
    if (!mounted || _disposed) return;
    _feedbackTimer?.cancel();
    _feedbackIcon.value = icon;
    _feedbackTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted && !_disposed) {
        _feedbackIcon.value = null;
      }
    });
  }

  List<PlaybackSession> _resolveTargetSessions() {
    final playback = ref.read(playbackFacadeProvider);
    final playing = playback.sessions.values
        .where((s) => s.effectivePlaying)
        .toList();
    if (playing.isNotEmpty) {
      _targetSessionIds
        ..clear()
        ..addAll(playing.map((s) => s.id));
      return playing;
    }

    final cached = _targetSessionIds
        .map((id) => playback.sessions[id])
        .whereType<PlaybackSession>()
        .toList();
    if (cached.isNotEmpty) {
      return cached;
    }

    final withLastPlayed =
        playback.sessions.values.where((s) => s.lastPlayedAt != null).toList()
          ..sort((a, b) => b.lastPlayedAt!.compareTo(a.lastPlayedAt!));
    if (withLastPlayed.isNotEmpty) {
      final mostRecent = withLastPlayed.first;
      _targetSessionIds.add(mostRecent.id);
      return [mostRecent];
    }

    final focused = playback.aggregateState.focusedSessionId;
    if (focused != null && playback.sessions.containsKey(focused)) {
      final session = playback.sessions[focused]!;
      _targetSessionIds.add(session.id);
      return [session];
    }

    if (playback.activeSessions.isNotEmpty) {
      final first = playback.activeSessions.first;
      _targetSessionIds.add(first.id);
      return [first];
    }

    return const <PlaybackSession>[];
  }

  Future<void> _handleDoubleTap() async {
    _onUserInteraction();
    final playback = ref.read(playbackFacadeProvider);
    final sessions = playback.sessions.values;
    final anyPlaying = sessions.any((s) => s.effectivePlaying);

    if (anyPlaying) {
      unawaited(AppInteractionFeedback.trigger(AppInteractionFeedbackType.tap));
      final playing = sessions.where((s) => s.effectivePlaying).toList();
      _targetSessionIds
        ..clear()
        ..addAll(playing.map((s) => s.id));
      await playback.pauseAllSessions();
      _showFeedback(icon: Icons.pause_rounded);
    } else {
      final targets = _resolveTargetSessions();
      if (targets.isNotEmpty) {
        unawaited(
          AppInteractionFeedback.trigger(AppInteractionFeedbackType.tap),
        );
        for (final session in targets) {
          if (!session.effectivePlaying) {
            await playback.toggleSessionPlayPause(session.id);
          }
        }
        _showFeedback(icon: Icons.play_arrow_rounded);
      }
    }
  }

  void _cancelHoldExit() {
    _touchStartPosition = null;
    _holdEngageHapticFired = false;
    if (_holdExitController.status == AnimationStatus.completed) {
      return;
    }
    if (_disableAnimations == true ||
        _holdExitController.value <= _holdVisibleThreshold) {
      _holdExitController.reset();
      _touchPosition = null;
      return;
    }
    unawaited(_holdExitController.reverse());
  }

  void _onPointerDown(PointerDownEvent event) {
    _onUserInteraction();
    if (_activePointerId != null) return;
    _activePointerId = event.pointer;
    _touchStartPosition = event.localPosition;
    _touchPosition = event.localPosition;
    _holdExitController.forward(from: 0.0);
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_activePointerId != event.pointer || _touchStartPosition == null) {
      return;
    }
    final distance = (event.localPosition - _touchStartPosition!).distance;
    if (distance > _moveCancelThreshold) {
      _cancelHoldExit();
    } else {
      _touchPosition = _touchStartPosition;
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    if (_activePointerId != event.pointer) return;
    _activePointerId = null;
    _cancelHoldExit();
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (_activePointerId != event.pointer) return;
    _activePointerId = null;
    _cancelHoldExit();
  }

  void _extendSleepTimer() {
    _cancelHoldExit();
    _onUserInteraction();
    final timer = ref.read(timerFacadeProvider);
    if (timer.state.active) {
      timer.extendCountdown(const Duration(minutes: 15));
    } else {
      timer.configureTimer(TimerMode.manual, const Duration(minutes: 15));
      timer.startCountdown();
    }
    unawaited(AppInteractionFeedback.trigger(AppInteractionFeedbackType.tap));
    _showFeedback(icon: Icons.more_time_rounded);
  }

  void _toggleSubtitlePreview() {
    _cancelHoldExit();
    _onUserInteraction();
    setState(() => _showSubtitlePreview = !_showSubtitlePreview);
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
  }

  Widget _buildBedtimeQuickAction({
    required Key key,
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onTap,
    required bool highContrast,
    bool iconOnly = false,
  }) {
    final fgAlpha = active
        ? (highContrast ? 0.90 : 0.72)
        : (highContrast ? 0.68 : 0.44);
    final bgAlpha = active
        ? (highContrast ? 0.22 : 0.14)
        : (highContrast ? 0.12 : 0.06);
    final fgColor = _bedtimeWarmForeground.withValues(alpha: fgAlpha);
    final bgColor = _bedtimeWarmForeground.withValues(alpha: bgAlpha);
    if (iconOnly) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: () {},
        child: IconButton(
          key: key,
          tooltip: label,
          isSelected: active,
          onPressed: onTap,
          style: appCompactIconButtonStyle(
            size: AppControlMetrics.compactIconButtonSize,
            iconSize: AppControlMetrics.chipIconSize,
            foregroundColor: fgColor,
            backgroundColor: bgColor,
          ),
          icon: Icon(icon),
        ),
      );
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onDoubleTap: () {},
      child: AppPillButton.outlined(
        key: key,
        onPressed: onTap,
        style: appCompactOutlinedButtonStyle(
          context,
          iconSize: AppControlMetrics.chipIconSize,
          foregroundColor: fgColor,
          backgroundColor: bgColor,
          side: BorderSide(
            color: _bedtimeWarmForeground.withValues(alpha: fgAlpha * 0.45),
          ),
          textStyle: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            letterSpacing: 0.3,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: AppControlMetrics.chipIconSize, color: fgColor),
            const SizedBox(width: AppSpacing.tight),
            Text(label),
          ],
        ),
      ),
    );
  }

  Widget _buildContent(
    double clockFontSize,
    bool compactHeight,
    double availableWidth,
  ) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final highContrast = _highContrast ?? false;
    final compactLandscape = compactHeight && availableWidth >= 440;
    final compactIconOnly = compactHeight && !compactLandscape;
    final hintColor = _bedtimeWarmForeground.withValues(
      alpha: highContrast ? 0.72 : 0.36,
    );
    final hint = Semantics(
      container: true,
      button: true,
      label: i18n.tr('bedtime_exit'),
      onTap: _confirmExit,
      child: AnimatedOpacity(
        key: const ValueKey<String>('bedtime_bottom_hint_fade'),
        opacity: _isIdleDimmed && !_showBackBlockedHint
            ? (highContrast ? 2 / 3 : 0.5)
            : 1.0,
        duration: _disableAnimations == true
            ? Duration.zero
            : const Duration(milliseconds: 900),
        curve: Curves.easeOut,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_showBackBlockedHint) ...[
              Text(
                i18n.tr('bedtime_back_blocked_hint'),
                key: const ValueKey<String>('bedtime_back_blocked_hint'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: hintColor,
                  fontSize: 12,
                  letterSpacing: 0.4,
                ),
              ),
              const SizedBox(height: AppSpacing.tight),
            ],
            Text(
              i18n.tr('bedtime_controls_hint'),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: hintColor,
                fontSize: 12,
                letterSpacing: 0.5,
              ),
            ),
          ],
        ),
      ),
    );
    final quickActions = AnimatedOpacity(
      opacity: _isIdleDimmed ? 0.25 : 1.0,
      duration: _disableAnimations == true
          ? Duration.zero
          : const Duration(milliseconds: 700),
      curve: Curves.easeOut,
      child: Wrap(
        spacing: AppSpacing.xs,
        runSpacing: AppSpacing.xs,
        alignment: WrapAlignment.center,
        children: [
          _buildBedtimeQuickAction(
            key: const ValueKey<String>('bedtime_extend_timer_button'),
            icon: Icons.more_time_rounded,
            label: i18n.tr('bedtime_extend_15m'),
            active: false,
            onTap: _extendSleepTimer,
            highContrast: highContrast,
            iconOnly: compactIconOnly,
          ),
          _buildBedtimeQuickAction(
            key: const ValueKey<String>('bedtime_subtitle_toggle_button'),
            icon: _showSubtitlePreview
                ? Icons.subtitles_rounded
                : Icons.subtitles_outlined,
            label: i18n.tr('bedtime_subtitle_preview'),
            active: _showSubtitlePreview,
            onTap: _toggleSubtitlePreview,
            highContrast: highContrast,
            iconOnly: compactIconOnly,
          ),
        ],
      ),
    );
    final clockAndTimer = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: _BedtimeClock(fontSize: clockFontSize),
        ),
        SizedBox(height: compactHeight ? 8 : 12),
        _BedtimeTimerStatus(showCountdown: !_isIdleDimmed),
      ],
    );
    final staticIdleOpacity = highContrast ? 0.38 : 0.22;
    final staticActiveOpacity = highContrast ? 0.56 : 0.36;
    final clock = RepaintBoundary(
      child: FadeTransition(
        opacity: _disableAnimations == true
            ? AlwaysStoppedAnimation(
                _isIdleDimmed ? staticIdleOpacity : staticActiveOpacity,
              )
            : _breathingAnimation,
        child: compactLandscape
            ? Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(child: clockAndTimer),
                  const SizedBox(width: AppSpacing.lg),
                  Flexible(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        quickActions,
                        if (_showSubtitlePreview) ...[
                          const SizedBox(height: AppSpacing.sm),
                          _BedtimeLiveSubtitle(
                            dimmed: _isIdleDimmed,
                            highContrast: highContrast,
                            compact: true,
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  clockAndTimer,
                  SizedBox(height: compactHeight ? AppSpacing.xs : AppSpacing.sm),
                  quickActions,
                  if (_showSubtitlePreview) ...[
                    SizedBox(
                      height: compactHeight ? AppSpacing.xs : AppSpacing.md,
                    ),
                    _BedtimeLiveSubtitle(
                      dimmed: _isIdleDimmed,
                      highContrast: highContrast,
                      compact: compactHeight,
                    ),
                  ],
                ],
              ),
      ),
    );
    // Lay out wrapped text before scaling the group on very short screens.
    return LayoutBuilder(
      builder: (context, bounds) => FittedBox(
        fit: BoxFit.scaleDown,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: bounds.maxWidth,
            maxWidth: bounds.maxWidth,
            minHeight: bounds.maxHeight,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const SizedBox.shrink(),
              Padding(padding: const EdgeInsets.only(bottom: 12), child: clock),
              hint,
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final safePadding = MediaQuery.paddingOf(context);
    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _handleBlockedBack();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarDividerColor: Colors.transparent,
          statusBarIconBrightness: Brightness.light,
          statusBarBrightness: Brightness.dark,
          systemNavigationBarIconBrightness: Brightness.light,
          systemStatusBarContrastEnforced: false,
          systemNavigationBarContrastEnforced: false,
        ),
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _onPointerDown,
            onPointerMove: _onPointerMove,
            onPointerUp: _onPointerUp,
            onPointerCancel: _onPointerCancel,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onDoubleTap: _handleDoubleTap,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final availableWidth = math.max(
                    0.0,
                    constraints.maxWidth - safePadding.horizontal - 40,
                  );
                  final availableHeight = math.max(
                    0.0,
                    constraints.maxHeight - safePadding.vertical,
                  );
                  final compactHeight = availableHeight < 420;
                  final clockFontSize = compactHeight
                      ? (availableHeight * 0.14).clamp(36.0, 68.0)
                      : 68.0;
                  final bottomHintMargin =
                      (compactHeight ? 16.0 : 32.0) + safePadding.bottom;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          20 + safePadding.left,
                          16 + safePadding.top,
                          20 + safePadding.right,
                          bottomHintMargin,
                        ),
                        child: _buildContent(
                          clockFontSize,
                          compactHeight,
                          availableWidth,
                        ),
                      ),
                      // Faint gesture feedback badge
                      IgnorePointer(
                        child: Center(
                          child: ValueListenableBuilder<IconData?>(
                            valueListenable: _feedbackIcon,
                            builder: (context, icon, _) => AnimatedSwitcher(
                              duration: _disableAnimations == true
                                  ? Duration.zero
                                  : const Duration(milliseconds: 180),
                              switchInCurve: kAppFadeCurve,
                              switchOutCurve: kAppFadeCurve,
                              child: icon == null
                                  ? const SizedBox.shrink(
                                      key: ValueKey<String>(
                                        'bedtime_feedback_empty',
                                      ),
                                    )
                                  : RepaintBoundary(
                                      key: ValueKey<IconData>(icon),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 20,
                                          vertical: AppSpacing.sm,
                                        ),
                                        decoration: BoxDecoration(
                                          color: _bedtimeWarmForeground
                                              .withValues(alpha: 0.08),
                                          borderRadius: BorderRadius.circular(
                                            AppDesignTokens.of(
                                              context,
                                            ).radiusOverlay,
                                          ),
                                        ),
                                        child: Icon(
                                          icon,
                                          color: _bedtimeWarmForeground
                                              .withValues(alpha: 0.35),
                                          size: 26,
                                        ),
                                      ),
                                    ),
                            ),
                          ),
                        ),
                      ),

                      // Long-press hold indicator
                      AnimatedBuilder(
                        animation: _holdExitController,
                        builder: (context, _) {
                          final rawProgress = _holdExitController.value;
                          if (rawProgress <= _holdVisibleThreshold) {
                            return const SizedBox.shrink();
                          }
                          final progress =
                              ((rawProgress - _holdVisibleThreshold) /
                                      (1.0 - _holdVisibleThreshold))
                                  .clamp(0.0, 1.0);
                          final fadeOpacity = (progress / 0.18).clamp(0.0, 1.0);

                          final pos =
                              _touchPosition ??
                              _touchStartPosition ??
                              Offset(
                                MediaQuery.sizeOf(context).width / 2,
                                MediaQuery.sizeOf(context).height / 2,
                              );

                          final preferredTop = pos.dy < safePadding.top + 104
                              ? pos.dy + 28
                              : pos.dy - 96;
                          return Positioned(
                            left: (pos.dx - 40).clamp(
                              safePadding.left,
                              math.max(
                                safePadding.left,
                                constraints.maxWidth - safePadding.right - 80,
                              ),
                            ),
                            top: preferredTop.clamp(
                              safePadding.top,
                              math.max(
                                safePadding.top,
                                constraints.maxHeight - safePadding.bottom - 80,
                              ),
                            ),
                            child: IgnorePointer(
                              child: RepaintBoundary(
                                child: SizedBox(
                                  width: 80,
                                  height: 80,
                                  child: Stack(
                                    alignment: Alignment.center,
                                    children: [
                                      Positioned.fill(
                                        child: CircularProgressIndicator(
                                          strokeCap: StrokeCap.round,
                                          value: progress,
                                          strokeWidth: 3,
                                          valueColor:
                                              AlwaysStoppedAnimation<Color>(
                                                _bedtimeWarmForeground
                                                    .withValues(
                                                      alpha: 0.4 * fadeOpacity,
                                                    ),
                                              ),
                                          backgroundColor:
                                              _bedtimeWarmForeground.withValues(
                                                alpha: 0.1 * fadeOpacity,
                                              ),
                                        ),
                                      ),
                                      Icon(
                                        Icons.lock_open_rounded,
                                        size: 20,
                                        color: _bedtimeWarmForeground
                                            .withValues(
                                              alpha:
                                                  math.min(
                                                    0.4,
                                                    0.15 + progress * 0.25,
                                                  ) *
                                                  fadeOpacity,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BedtimeClock extends StatefulWidget {
  const _BedtimeClock({this.fontSize = 68});

  final double fontSize;

  @override
  State<_BedtimeClock> createState() => _BedtimeClockState();
}

class _BedtimeClockState extends State<_BedtimeClock>
    with WidgetsBindingObserver {
  // Deterministic cyclic ±10px offset per minute to reduce OLED burn-in.
  static const List<Offset> _burnInOffsets = <Offset>[
    Offset(0, 0),
    Offset(6, -4),
    Offset(10, 2),
    Offset(5, 8),
    Offset(-3, 10),
    Offset(-9, 6),
    Offset(-10, -2),
    Offset(-6, -8),
    Offset(2, -10),
    Offset(8, -6),
    Offset(4, 4),
    Offset(-4, 4),
    Offset(-8, -4),
    Offset(0, 8),
    Offset(9, -1),
    Offset(-5, -10),
  ];

  Timer? _tick;
  bool _tickerModeEnabled = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerModeEnabled = TickerMode.valuesOf(context).enabled;
    _scheduleTick();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _scheduleTick();
    if (_tick?.isActive == true) setState(() {});
  }

  void _scheduleTick() {
    _tick?.cancel();
    _tick = null;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (!_tickerModeEnabled ||
        (lifecycle != null &&
            lifecycle != AppLifecycleState.resumed &&
            lifecycle != AppLifecycleState.inactive)) {
      return;
    }
    final now = DateTime.now();
    final msUntilNextMinute = (60 - now.second) * 1000 - now.millisecond + 50;
    _tick = Timer(Duration(milliseconds: math.max(100, msUntilNextMinute)), () {
      setState(() {});
      _scheduleTick();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final minuteIndex = now.hour * 60 + now.minute;
    final burnInOffset = _burnInOffsets[minuteIndex % _burnInOffsets.length];
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.xs),
      child: Transform.translate(
        key: const ValueKey<String>('bedtime_clock_shift'),
        offset: burnInOffset,
        child: Text(
          formatClockTime(now.hour, now.minute),
          style: TextStyle(
            color: _bedtimeWarmForeground,
            fontSize: widget.fontSize,
            fontWeight: FontWeight.w200,
            letterSpacing: 2,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

class _BedtimeTimerStatus extends ConsumerWidget {
  const _BedtimeTimerStatus({required this.showCountdown});

  final bool showCountdown;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    // Idle countdown ticks do not change the visible timer status.
    final (icon, labelKey, remaining, resumeTarget) = ref.watch(
      timerStateProvider.select((state) {
        final timer = state.value ?? ref.read(timerFacadeProvider).state;
        final remaining = timer.remaining;
        final hasRemaining = remaining != null && remaining > Duration.zero;
        if (timer.stopAfterCurrentTrack && remaining == Duration.zero) {
          return (
            Icons.music_note_rounded,
            'waiting_for_track_end',
            null,
            null,
          );
        }
        if (timer.active && hasRemaining) {
          return (
            Icons.timer_rounded,
            'sleep_countdown',
            showCountdown ? remaining : null,
            null,
          );
        }
        if (timer.autoResumeAt != null) {
          return (
            Icons.restore_rounded,
            'waiting_for_auto_resume',
            null,
            showCountdown ? timer.autoResumeAt : null,
          );
        }
        if (timer.mode == TimerMode.trigger &&
            (timer.duration ?? Duration.zero) > Duration.zero &&
            hasRemaining) {
          return (
            Icons.schedule_rounded,
            'waiting_to_start_countdown',
            null,
            null,
          );
        }
        return (Icons.nights_stay_rounded, 'no_timer_set', null, null);
      }),
    );
    final label = i18n.tr(labelKey);

    Widget buildRow(String timerText) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 14,
            color: _bedtimeWarmForeground.withValues(alpha: 0.85),
          ),
          const SizedBox(width: AppSpacing.tight),
          Flexible(
            child: Text(
              timerText,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: _bedtimeWarmForeground.withValues(alpha: 0.85),
                fontSize: 13,
                fontWeight: FontWeight.w400,
                letterSpacing: 0.5,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      );
    }

    if (resumeTarget != null) {
      return TargetCountdownBuilder(
        target: resumeTarget,
        builder: (context, remaining) =>
            buildRow('$label  ${formatDurationCompact(remaining)}'),
      );
    }
    return buildRow(
      remaining == null ? label : '$label  ${formatDurationCompact(remaining)}',
    );
  }
}

class _BedtimeLiveSubtitle extends ConsumerWidget {
  const _BedtimeLiveSubtitle({
    required this.dimmed,
    required this.highContrast,
    this.compact = false,
  });

  final bool dimmed;
  final bool highContrast;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeId = ref.watch(
      playbackStateProvider.select((state) {
        final playback = ref.read(playbackFacadeProvider);
        return state.value?.focusedSessionId ??
            playback.aggregateState.focusedSessionId ??
            (playback.activeSessions.isNotEmpty
                ? playback.activeSessions.first.id
                : null);
      }),
    );
    if (activeId == null) return const SizedBox.shrink();
    // Project only subtitle-relevant playback fields so track advances rebind
    // immediately while volume or metadata changes do not rebuild subtitles.
    final hasSession = ref.watch(
      playbackSessionProvider(activeId).select((session) {
        if (session == null) return null;
        return (
          session.id,
          session.currentTrackPath,
          session.progressStream,
          session.effectivePlaying,
          session.state,
          session.speed,
          session.duration,
        );
      }),
    );
    if (hasSession == null) return const SizedBox.shrink();
    final snapshot = ref.read(playbackSessionProvider(activeId));
    if (snapshot == null) return const SizedBox.shrink();
    final alpha = dimmed
        ? (highContrast ? 0.42 : 0.24)
        : (highContrast ? 0.78 : 0.56);
    final minHeight = compact ? 20.0 : 36.0;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: 320, minHeight: minHeight),
      child: PlaybackSubtitleCueBuilder(
        session: snapshot,
        builder: (context, subtitleText) {
          final text = subtitleText?.trim();
          if (text == null || text.isEmpty) {
            return SizedBox(height: minHeight);
          }
          return Text(
            text,
            key: const ValueKey<String>('bedtime_live_subtitle_text'),
            textAlign: TextAlign.center,
            maxLines: compact ? 1 : 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: _bedtimeWarmForeground.withValues(alpha: alpha),
              fontSize: 13,
              height: 1.45,
              letterSpacing: 0.2,
            ),
          );
        },
      ),
    );
  }
}
