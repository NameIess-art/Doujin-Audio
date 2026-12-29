import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/presentation/app_presentation_providers.dart';
import '../../../../app/state/app_runtime_providers.dart';
import '../../../../app/theme/app_design_tokens.dart';
import '../../../../app/theme/app_styles.dart';
import '../../../../core/widgets/app_fixed_extent_wheel.dart';
import '../../../../core/widgets/app_slider_themes.dart';
import '../../../../core/widgets/app_transitions.dart';
import '../../../../core/widgets/interaction_effects.dart';
import '../../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../application/playback_facade.dart';
import '../../application/playback_session_snapshot.dart';
import 'playlist_shared_helpers.dart';

class SpeedWheelPage extends ConsumerStatefulWidget {
  const SpeedWheelPage({
    super.key,
    required this.session,
    required this.playback,
  });

  final PlaybackSessionSnapshot session;
  final PlaybackFacade playback;

  @override
  ConsumerState<SpeedWheelPage> createState() => _SpeedWheelPageState();
}

class _SpeedWheelPageState extends ConsumerState<SpeedWheelPage> {
  late final ValueNotifier<int> _selection;
  int get _selectedIndex => _selection.value;
  bool _scrolling = false;
  bool _isAdjusting = false;
  int _adjustmentGeneration = 0;
  int _committedGeneration = -1;

  List<double> get _speeds => PlaybackFacade.playbackSpeedOptions;

  @override
  void initState() {
    super.initState();
    _selection = ValueNotifier(_nearestSpeedIndex(widget.session.speed));
  }

  @override
  void didUpdateWidget(covariant SpeedWheelPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session.id != widget.session.id ||
        (oldWidget.session.speed != widget.session.speed && !_isAdjusting)) {
      _isAdjusting = false;
      _adjustmentGeneration++;
      final nextIndex = _nearestSpeedIndex(
        widget.playback.sessionById(widget.session.id)?.speed ??
            widget.session.speed,
      );
      if (nextIndex != _selectedIndex) {
        _selection.value = nextIndex;
      }
    }
  }

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  int _nearestSpeedIndex(double speed) {
    var bestIndex = 0;
    var bestDistance = double.infinity;
    for (var index = 0; index < _speeds.length; index++) {
      final distance = (_speeds[index] - speed).abs();
      if (distance < bestDistance) {
        bestDistance = distance;
        bestIndex = index;
      }
    }
    return bestIndex;
  }

  void _setSpeedIndex(int index) {
    final nextIndex = index.clamp(0, _speeds.length - 1);
    _isAdjusting = true;
    _adjustmentGeneration++;
    if (_selectedIndex != nextIndex) {
      // AppFixedExtentWheel already triggers a selection haptic per item step.
      _selection.value = nextIndex;
    }
  }

  Future<void> _commitSpeed() async {
    final generation = _adjustmentGeneration;
    final sessionId = widget.session.id;
    await widget.playback.setSessionSpeed(sessionId, _speeds[_selectedIndex]);
    if (!mounted ||
        widget.session.id != sessionId ||
        generation != _adjustmentGeneration) {
      return;
    }
    setState(() => _isAdjusting = false);
  }

  void _finishAdjustment() {
    if (!_isAdjusting || _committedGeneration == _adjustmentGeneration) return;
    _committedGeneration = _adjustmentGeneration;
    unawaited(_commitSpeed());
  }

  void _resetSpeed() {
    _setSpeedIndex(_nearestSpeedIndex(1));
    _finishAdjustment();
    unawaited(widget.playback.setSessionPitch(widget.session.id, 1.0));
  }

  static double _pitchToSemitones(double pitch) =>
      (12.0 * (math.log(pitch.clamp(0.5, 2.0)) / math.ln2)).clamp(-12.0, 12.0);

  static double _semitonesToPitch(double semitones) =>
      math.pow(2.0, semitones.clamp(-12.0, 12.0) / 12.0).toDouble();

  static String _formatSemitones(double semitones) {
    final rounded = semitones.round();
    if (rounded == 0) return '0 st';
    return '${rounded > 0 ? '+' : ''}$rounded st';
  }

  @override
  Widget build(BuildContext context) {
    final detail = ref.watch(
      sessionDetailTransportProvider(
        widget.session.id,
      ).select((state) => (state?.speed, state?.audioEffects.pitch)),
    );
    final speed = detail.$1 ?? widget.session.speed;
    final pitch = detail.$2 ?? widget.session.audioEffects.pitch;
    final semitones = _pitchToSemitones(pitch).roundToDouble();

    if (!_isAdjusting) {
      final nextIndex = _nearestSpeedIndex(
        widget.playback.sessionById(widget.session.id)?.speed ?? speed,
      );
      if (nextIndex != _selectedIndex) {
        _selection.value = nextIndex;
      }
    }

    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isPitchDefault = (pitch - 1.0).abs() < 0.005;

    final controls = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        Center(
          child: ValueListenableBuilder<int>(
            valueListenable: _selection,
            builder: (context, index, _) {
              final selectedSpeed = _speeds[index];
              return AnimatedSwitcher(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 140),
                switchInCurve: kAppSpringCurve,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: AppInteractionEffects.of(context).buildScaleTransition(
                    scale: Tween<double>(
                      begin: 0.94,
                      end: 1.0,
                    ).animate(animation),
                    child: child,
                  ),
                ),
                child: Text(
                  formatSpeedValue(selectedSpeed),
                  key: ValueKey<double>(selectedSpeed),
                  style: Theme.of(context).textTheme.displaySmall?.copyWith(
                    color: cs.onSurface,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification is ScrollStartNotification) {
                _scrolling = true;
                _isAdjusting = true;
                _adjustmentGeneration++;
              }
              if (notification is ScrollEndNotification) {
                _scrolling = false;
                _finishAdjustment();
              }
              return false;
            },
            child: ValueListenableBuilder<int>(
              valueListenable: _selection,
              builder: (context, index, _) => AppFixedExtentWheel(
                key: const ValueKey('playback_speed_wheel'),
                value: index,
                itemCount: _speeds.length,
                labelAt: (i) => formatSpeedValue(_speeds[i]),
                itemExtent: 52,
                fontSize: 26,
                selectionColor: cs.primary.withValues(alpha: 0.10),
                onChanged: (i) {
                  _setSpeedIndex(i);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && !_scrolling) _finishAdjustment();
                  });
                },
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: cs.surfaceContainer,
            borderRadius: BorderRadius.circular(tokens.radiusSection),
            border: Border.all(color: appOverlayBorderColor(cs, tokens)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.music_note_rounded,
                    size: 16,
                    color: isPitchDefault ? cs.onSurfaceVariant : cs.primary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      i18n.tr('playback_pitch'),
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    '${_formatSemitones(semitones)} (${pitch.toStringAsFixed(2)}x)',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: isPitchDefault ? cs.onSurfaceVariant : cs.primary,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              SliderTheme(
                data: appCompactSliderTheme(context),
                child: Slider(
                  key: const ValueKey('playback_pitch_slider'),
                  value: semitones,
                  min: -12,
                  max: 12,
                  divisions: 24,
                  onChanged: (value) {
                    unawaited(
                      widget.playback.setSessionPitch(
                        widget.session.id,
                        _semitonesToPitch(value.roundToDouble()),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        ValueListenableBuilder<int>(
          valueListenable: _selection,
          child: Text(i18n.tr('speed_reset')),
          builder: (context, index, child) => FilledButton.tonal(
            key: const ValueKey<String>('restore_playback_speed'),
            style: sessionDetailResetButtonStyle(context),
            onPressed: (_speeds[index] - 1.0).abs() < 0.001 && isPitchDefault
                ? null
                : _resetSpeed,
            child: child!,
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: consoleContentPadding,
        child: SizedBox(
          // Keep a usable wheel, pitch bar and reset action in short panels.
          height: constraints.maxHeight.clamp(290.0, double.infinity),
          child: controls,
        ),
      ).withWindowsSmoothScroll(),
    );
  }
}
