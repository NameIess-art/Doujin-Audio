import '../../../core/widgets/app_transitions.dart';
import 'playback_providers.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DeviceGestureSettings;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../app/localization/app_language_provider.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../app/theme/theme_provider.dart' show appReadableOnColor;
import '../application/audio_state_services.dart' show TimerStateSliceData;
import '../application/timer_facade.dart';
import '../domain/playback_mode.dart';
import '../../settings/application/permission_status_service.dart';
import '../../../core/media/time_text_formatters.dart';
import '../application/timer_runtime_calculator.dart';
import '../../../core/ui/ui_operation_service.dart';
import '../../../core/ui/ui_interaction_coordinator.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_fixed_extent_wheel.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/confirm_action_dialog.dart';
import '../../../core/widgets/target_countdown_builder.dart';
import '../../../core/widgets/mobile_overlay_inset.dart';
import '../../../core/widgets/page_header_inset.dart';
import '../../../core/widgets/top_page_header.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';

part 'timer_tab_body.dart';
part 'timer_tab_detail_body.dart';
part 'timer_tab_widgets.dart';
part 'timer_tab_countdown_widgets.dart';

const double kTimerCompactPanelHeight = 448;

Future<void> showTimerSettingsPanel(
  BuildContext context, {
  required bool initialCompactDetail,
}) {
  final i18n = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(appLanguageProviderInstanceProvider);
  return showAppOverlayPanel<void>(
    context: context,
    barrierLabel: i18n.tr('close'),
    maxHeight: kTimerCompactPanelHeight,
    builder: (_) => TimerTab(
      showHeader: false,
      useSafeArea: false,
      compactOnly: true,
      initialCompactDetail: initialCompactDetail,
    ),
  );
}

class TimerTab extends ConsumerStatefulWidget {
  const TimerTab({
    super.key,
    this.showHeader = true,
    this.useSafeArea = true,
    this.compactOnly = false,
    this.initialCompactDetail = false,
  });

  final bool showHeader;
  final bool useSafeArea;
  final bool compactOnly;
  final bool initialCompactDetail;

  @override
  ConsumerState<TimerTab> createState() => _TimerTabState();
}

class _TimerTabState extends ConsumerState<TimerTab>
    with WidgetsBindingObserver {
  static const TimerRuntimeCalculator _timerRuntimeCalculator =
      TimerRuntimeCalculator();
  final _durationDraft = ValueNotifier(const Duration(minutes: 30));
  TimerFacade? _editingTimer;
  TimerMode _selectedMode = TimerMode.manual;
  bool _showCompactDetail = false;
  bool _draftInitialized = false;
  String? _lastExternalDraftKey;
  int _localDraftGeneration = 0;
  Future<_TimerReliabilityStatus>? _reliabilityStatusFuture;
  bool _reliabilityRefreshNeeded = true;
  late final String _reliabilityLoadKey =
      'timer_reliability:${identityHashCode(this)}';

  void _setLocalState(VoidCallback fn) => setState(fn);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _showCompactDetail = widget.initialCompactDetail;
    if (defaultTargetPlatform == TargetPlatform.windows) {
      // Seed the wheels before their first layout. Applying the draft after
      // paint makes them scroll away from their defaults as the panel opens.
      _syncDraftFromState(
        ref.read(timerConfigurationUiProvider),
        ref.read(timerFacadeProvider),
        beforeLayout: true,
      );
    }
  }

  ModalRoute<dynamic>? _route;

  @override
  void dispose() {
    unawaited(_editingTimer?.flushTimerDraft());
    _durationDraft.dispose();
    UiInteractionCoordinator.instance.cancelCommit(_reliabilityLoadKey);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshReliabilityStatus();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      unawaited(_editingTimer?.flushTimerDraft());
    }
  }

  void _refreshReliabilityStatus() {
    if (!mounted || defaultTargetPlatform == TargetPlatform.windows) return;
    _reliabilityRefreshNeeded = true;
    _scheduleReliabilityRefresh();
  }

  void _scheduleReliabilityRefresh() {
    if (defaultTargetPlatform == TargetPlatform.windows) return;
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _reliabilityLoadKey,
      commit: () {
        if (!mounted ||
            !_reliabilityRefreshNeeded ||
            !(_route?.isCurrent ?? true)) {
          return;
        }
        _reliabilityRefreshNeeded = false;
        final reliabilityStatus = _loadReliabilityStatus();
        setState(() {
          _reliabilityStatusFuture = reliabilityStatus;
        });
      },
    );
  }

  Duration get _pickedDuration => _durationDraft.value;

  PermissionStatusService get _permissionStatusService =>
      ref.read(permissionStatusServiceProvider);

  String _draftKey(TimerMode mode, Duration duration) =>
      '${mode.index}:${duration.inSeconds}';

  String _facadeDraftKey(TimerStateSliceData state) {
    final expired =
        state.duration != null &&
        !state.active &&
        state.remaining != null &&
        state.remaining! <= Duration.zero;
    final duration = expired
        ? state.draftDuration
        : state.duration ?? state.remaining ?? state.draftDuration;
    final mode = expired ? state.draftMode : (state.mode ?? state.draftMode);
    return _draftKey(mode, duration);
  }

  void _commitLocalDraft(
    TimerFacade timer,
    TimerMode mode,
    Duration duration, {
    bool coalesce = false,
  }) {
    _localDraftGeneration++;
    if (duration > Duration.zero) {
      _draftInitialized = true;
      _lastExternalDraftKey = _draftKey(mode, duration);
      _editingTimer = timer;
      timer.setTimerDraft(mode, duration, coalesce: coalesce);
    }
  }

  void _syncDraftFromState(
    TimerConfigurationUiState state,
    TimerFacade timer, {
    bool beforeLayout = false,
  }) {
    if (timer.hasPendingDraftUpdate) return;
    final duration = state.selectedDuration;
    final mode = state.expired
        ? state.draftMode
        : (state.mode ?? state.draftMode);
    final key = _draftKey(mode, duration);
    if (_draftInitialized && key != _facadeDraftKey(timer.state)) {
      return;
    }
    if (_draftInitialized && _lastExternalDraftKey == key) {
      return;
    }
    _draftInitialized = true;
    _lastExternalDraftKey = key;
    final nextDuration = Duration(
      hours: duration.inHours.clamp(0, 12),
      minutes: duration.inMinutes.remainder(60),
      seconds: duration.inSeconds.remainder(60),
    );
    if (_pickedDuration == nextDuration && _selectedMode == mode) {
      return;
    }
    if (beforeLayout) {
      _durationDraft.value = nextDuration;
      _selectedMode = mode;
      return;
    }
    final generation = _localDraftGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          generation != _localDraftGeneration ||
          _lastExternalDraftKey != key) {
        return;
      }
      _durationDraft.value = nextDuration;
      if (_selectedMode != mode) setState(() => _selectedMode = mode);
    });
  }

  String _fmtClockTime(int h, int m) => formatClockTime(h, m);

  String _fmtDuration(Duration d) => formatDurationHms(d);

  void _onConfirm(TimerFacade timer) {
    if (_pickedDuration == Duration.zero) return;
    _localDraftGeneration++;
    _draftInitialized = true;
    _lastExternalDraftKey = _draftKey(_selectedMode, _pickedDuration);
    timer.configureTimer(_selectedMode, _pickedDuration);
    if (_selectedMode == TimerMode.manual) {
      timer.startCountdown();
    }
    if (widget.compactOnly && mounted) {
      setState(() => _showCompactDetail = true);
    }
  }

  String _modeTitle(AppLanguageProvider i18n, TimerMode mode) {
    return mode == TimerMode.manual
        ? i18n.tr('manual_start')
        : i18n.tr('auto_start_after_play');
  }

  String _modeSubtitle(AppLanguageProvider i18n, TimerMode mode) {
    return mode == TimerMode.manual
        ? i18n.tr('manual_start_subtitle')
        : i18n.tr('trigger_start_subtitle');
  }

  Future<bool> _canScheduleExactAlarms() async {
    return _permissionStatusService.isGranted(PermissionCapability.exactAlarms);
  }

  Future<bool> _isIgnoringBatteryOptimizations() async {
    return _permissionStatusService.isGranted(
      PermissionCapability.backgroundRun,
    );
  }

  Future<void> _openExactAlarmSettings() async {
    await _permissionStatusService.openSettings(
      PermissionCapability.exactAlarms,
    );
  }

  Future<void> _openBackgroundRunSettings() async {
    await _permissionStatusService.openSettings(
      PermissionCapability.backgroundRun,
    );
  }

  Future<_TimerReliabilityStatus> _loadReliabilityStatus() async {
    return ref
        .read(uiOperationServiceProvider)
        .run<_TimerReliabilityStatus>(
          scope: UiOperationScope.timerReliability,
          labelKey: 'timer_reliability_checking',
          task: (_) async {
            final (exactAlarms, backgroundRun, diagnostics) = await (
              _canScheduleExactAlarms(),
              _isIgnoringBatteryOptimizations(),
              _permissionStatusService.loadBackgroundRunDiagnostics().catchError(
                (Object _, StackTrace _) => null,
              ),
            ).wait;
            return _TimerReliabilityStatus(
              exactAlarmsEnabled: exactAlarms,
              backgroundRunAllowed: backgroundRun,
              sleepStandbyOptimizationEnabled:
                  diagnostics?.sleepStandbyOptimizationEnabled == true,
            );
          },
        );
  }

  Future<void> _setAutoResumeWithCapabilityCheck(
    TimerFacade timer, {
    required bool enabled,
    required int hour,
    required int minute,
    required bool promptForCapability,
  }) async {
    timer.setAutoResume(enabled, hour, minute);
    if (!promptForCapability ||
        defaultTargetPlatform == TargetPlatform.windows) {
      return;
    }
    final canScheduleExactAlarms = await _canScheduleExactAlarms();
    if (canScheduleExactAlarms || !mounted) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final openSettings = await showConfirmActionDialog(
      context: context,
      title: i18n.tr('exact_alarm_permission_title'),
      message: i18n.tr('exact_alarm_permission_message'),
      cancelLabel: i18n.tr('later'),
      confirmLabel: i18n.tr('open_exact_alarm_settings'),
      icon: Icons.alarm_on_rounded,
      confirmIcon: Icons.settings_rounded,
      isDestructive: false,
    );
    if (!mounted || !openSettings) return;
    await _openExactAlarmSettings();
  }

  @override
  Widget build(BuildContext context) {
    final page = _buildTimerTab(context);
    return Builder(
      builder: (context) {
        _route = ModalRoute.of(context);
        if (_reliabilityRefreshNeeded && (_route?.isCurrent ?? true)) {
          _scheduleReliabilityRefresh();
        }
        return page;
      },
    );
  }
}

class _TimerReliabilityStatus {
  const _TimerReliabilityStatus({
    required this.exactAlarmsEnabled,
    required this.backgroundRunAllowed,
    this.sleepStandbyOptimizationEnabled = false,
  });

  final bool exactAlarmsEnabled;
  final bool backgroundRunAllowed;
  final bool sleepStandbyOptimizationEnabled;

  bool get isStronglyReliable =>
      exactAlarmsEnabled &&
      backgroundRunAllowed &&
      !sleepStandbyOptimizationEnabled;
}
