part of 'timer_tab.dart';

extension _TimerTabBody on _TimerTabState {
  Widget _buildTimerTab(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final timer = ref.read(timerFacadeProvider);
    final timerSlice = ref.watch(timerConfigurationUiProvider);
    _syncDraftFromState(timerSlice, timer);
    final cs = Theme.of(context).colorScheme;
    final timerConfigured = timerSlice.duration != null;
    final timerActive = timerSlice.active;
    final timerExpired = timerSlice.expired;
    final autoResumeCountdownTarget = _TimerTabState._timerRuntimeCalculator
        .autoResumeCountdownTarget(
          timerExpired: timerExpired && !timerSlice.stopAfterCurrentTrack,
          autoResumeEnabled: timerSlice.autoResumeEnabled,
          autoResumeAt: timerSlice.autoResumeAt,
          hour: timerSlice.autoResumeHour,
          minute: timerSlice.autoResumeMinute,
          now: DateTime.now(),
        );
    final timerWaitingTrigger = timerSlice.waitingTrigger;
    final summaryMode = timerExpired
        ? _selectedMode
        : (timerSlice.mode ?? _selectedMode);
    final draftModeTitle = _modeTitle(i18n, summaryMode);
    final showCompactOnly = widget.compactOnly;
    final showCompactDetail =
        showCompactOnly && _showCompactDetail && timerConfigured;
    Future<TimeOfDay?> showAutoResumeTimePicker() {
      // TimePickerDialog's internal Dialog adds horizontal insetPadding (16 * 2)
      // and padding (24 * 2). In landscape dial mode it needs up to 524 * 1.1
      // (~577) + 48 + 32 = ~657px so the dial and actions are never clipped.
      const dialogHorizontalInset = 32.0;
      const landscapeDialDialogMaxWidth = 628.0 + dialogHorizontalInset;
      return showAppDialog<TimeOfDay>(
        context: context,
        // TimePickerDialog already applies Dialog.insetPadding (horizontal: 16,
        // vertical: 24 in dial mode), so avoid doubling the horizontal inset.
        outerPadding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        maxWidth: landscapeDialDialogMaxWidth,
        builder: (ctx) {
          final theme = Theme.of(ctx);
          final media = MediaQuery.of(ctx);
          final isLandscape = media.orientation == Orientation.landscape;
          // Match showTimerSettingsPanel's visible width on portrait mobile.
          final portraitWidth =
              (media.size.width -
                      media.padding.horizontal -
                      dialogHorizontalInset)
                  .clamp(0.0, kAppOverlayPanelMobileMaxWidth);
          return MediaQuery(
            data: media.copyWith(alwaysUse24HourFormat: true),
            child: ScrollConfiguration(
              // AppScrollBehavior applies AlwaysScrollableScrollPhysics globally,
              // letting TimePickerDialog's nested ScrollViews steal drags from the
              // clock dial even when there is no overflow.
              behavior: ScrollConfiguration.of(ctx).copyWith(
                scrollbars: false,
                physics: const ClampingScrollPhysics(),
              ),
              child: Theme(
                data: isLandscape
                    ? theme
                    : theme.copyWith(
                        dialogTheme: theme.dialogTheme.copyWith(
                          constraints: BoxConstraints(
                            minWidth: portraitWidth,
                            maxWidth: portraitWidth,
                          ),
                        ),
                      ),
                child: TimePickerDialog(
                  initialTime: TimeOfDay(
                    hour: timerSlice.autoResumeHour,
                    minute: timerSlice.autoResumeMinute,
                  ),
                  helpText: i18n.tr('choose_auto_resume_time'),
                ),
              ),
            ),
          );
        },
      );
    }

    Future<void> pickAutoResumeTime() async {
      final picked = await showAutoResumeTimePicker();
      if (picked != null) {
        timer.setAutoResume(
          timerSlice.autoResumeEnabled,
          picked.hour,
          picked.minute,
        );
      }
    }

    Widget buildReliabilityCard() {
      return FutureBuilder<_TimerReliabilityStatus>(
        future: _reliabilityStatusFuture,
        builder: (context, snapshot) {
          final status = snapshot.data;
          if (snapshot.connectionState != ConnectionState.done &&
              status == null) {
            return _TimerPanelCard(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: AppLoadingTitle(
                  loading: true,
                  child: Text(i18n.tr('timer_reliability_checking')),
                ),
              ),
            );
          }

          if (status == null) {
            return AppOperationFeedback(
              message: i18n.tr('operation_failed_retry'),
              onAction: _refreshReliabilityStatus,
              actionLabel: i18n.tr('retry'),
            );
          }
          final toneColor = status.isStronglyReliable ? cs.primary : cs.error;
          final summary = status.isStronglyReliable
              ? i18n.tr('timer_reliability_ready')
              : i18n.tr('timer_reliability_missing');
          final detail = [
            status.exactAlarmsEnabled
                ? i18n.tr('exact_alarm_permission_ready')
                : i18n.tr('exact_alarm_permission_missing'),
            status.backgroundRunAllowed
                ? i18n.tr('allow_background_run_ready')
                : i18n.tr('allow_background_run_subtitle'),
            if (status.sleepStandbyOptimizationEnabled)
              i18n.tr('permission_sleep_standby_warning'),
          ].join('\n');

          return _TimerPanelCard(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        status.isStronglyReliable
                            ? Icons.verified_user_rounded
                            : Icons.gpp_maybe_rounded,
                        color: toneColor,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          summary,
                          style: Theme.of(context).textTheme.titleSmall
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(detail, style: Theme.of(context).textTheme.bodySmall),
                  if (!status.isStronglyReliable) ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (!status.exactAlarmsEnabled)
                          AppPillButton.outlined(
                            onPressed: () {
                              unawaited(_openExactAlarmSettings());
                            },
                            child: Text(i18n.tr('open_exact_alarm_settings')),
                          ),
                        if (!status.backgroundRunAllowed ||
                            status.sleepStandbyOptimizationEnabled)
                          AppPillButton.outlined(
                            onPressed: () {
                              unawaited(_openBackgroundRunSettings());
                            },
                            child: Text(i18n.tr('allow_background_run')),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      );
    }

    Widget buildConfiguratorSection({required bool compactMode}) {
      final sectionChildren = [
        KeyedSubtree(
          key: const ValueKey('timer_compact_title'),
          child: AppEditPanelHeader(
            icon: Icons.timer_rounded,
            title: i18n.tr('set_countdown'),
            subtitle: compactMode ? null : _modeSubtitle(i18n, _selectedMode),
          ),
        ),
        SizedBox(height: compactMode ? 8 : 16),
        ValueListenableBuilder<Duration>(
          valueListenable: _durationDraft,
          builder: (context, duration, _) =>
              NotificationListener<ScrollEndNotification>(
                onNotification: (_) {
                  unawaited(timer.flushTimerDraft());
                  return false;
                },
                child: _DurationPicker(
                  hours: duration.inHours,
                  minutes: duration.inMinutes.remainder(60),
                  seconds: duration.inSeconds.remainder(60),
                  showLabels: !compactMode,
                  onChanged: ({hours, minutes, seconds}) {
                    final current = _pickedDuration;
                    final picked = Duration(
                      hours: hours ?? current.inHours,
                      minutes: minutes ?? current.inMinutes.remainder(60),
                      seconds: seconds ?? current.inSeconds.remainder(60),
                    );
                    _durationDraft.value = picked;
                    _commitLocalDraft(
                      timer,
                      _selectedMode,
                      picked,
                      coalesce: !MediaQuery.disableAnimationsOf(context),
                    );
                  },
                ),
              ),
        ),
        SizedBox(height: compactMode ? 8 : 14),
        if (!compactMode) ...[
          _TimerFieldLabel(
            icon: Icons.bolt_rounded,
            text: i18n.tr('timer_presets_label'),
          ),
          const SizedBox(height: 8),
        ],
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final minutes in const [15, 30, 45, 60])
              ValueListenableBuilder<Duration>(
                valueListenable: _durationDraft,
                builder: (context, duration, _) {
                  final presetDuration = Duration(minutes: minutes);
                  final selected = duration == presetDuration;
                  const radius = AppRadius.borderCapsule;
                  return Material(
                    color: selected
                        ? cs.primaryContainer
                        : cs.surfaceContainerHighest,
                    shape: StadiumBorder(
                      side: BorderSide(
                        color: selected ? cs.primary : cs.outlineVariant,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: AppEntryInkWell(
                      key: ValueKey('timer_preset_${minutes}m'),
                      borderRadius: radius,
                      onTap: () {
                        AppInteractionFeedback.trigger(
                          AppInteractionFeedbackType.selection,
                        );
                        _durationDraft.value = presetDuration;
                        _commitLocalDraft(timer, _selectedMode, presetDuration);
                      },
                      child: Container(
                        constraints: const BoxConstraints(
                          minHeight: AppControlMetrics.chipMinHeight,
                        ),
                        padding: AppControlMetrics.pillChipPadding,
                        child: Center(
                          widthFactor: 1,
                          heightFactor: 1,
                          child: Text(
                            i18n.tr('minutes_duration', {'count': minutes}),
                            style: Theme.of(context).textTheme.labelMedium
                                ?.copyWith(
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                  color: selected
                                      ? cs.onPrimaryContainer
                                      : cs.onSurfaceVariant,
                                  fontWeight: FontWeight.w700,
                                ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
        SizedBox(height: compactMode ? 8 : 18),
        if (!compactMode) ...[
          _TimerFieldLabel(
            icon: Icons.tune_rounded,
            text: i18n.tr('start_mode'),
          ),
          const SizedBox(height: 8),
        ],
        _ModeSelector(
          value: _selectedMode,
          showSubtitle: !compactMode,
          compact: compactMode,
          onChanged: (mode) {
            if (_selectedMode != mode) {
              AppInteractionFeedback.trigger(
                AppInteractionFeedbackType.selection,
              );
            }
            _setLocalState(() {
              _selectedMode = mode;
              _commitLocalDraft(timer, mode, _pickedDuration);
            });
          },
        ),
      ];
      final confirmControls = ValueListenableBuilder<Duration>(
        valueListenable: _durationDraft,
        builder: (_, duration, _) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppPrimaryButton(
              onPressed: duration == Duration.zero
                  ? null
                  : () {
                      AppInteractionFeedback.trigger(
                        AppInteractionFeedbackType.confirmation,
                      );
                      _onConfirm(timer);
                    },
              icon: _selectedMode == TimerMode.manual
                  ? Icons.play_arrow_rounded
                  : Icons.sensors_rounded,
              label: _selectedMode == TimerMode.manual
                  ? i18n.tr('confirm_start_now')
                  : i18n.tr('confirm_wait_playback'),
            ),
            AnimatedSectionReveal(
              visible: duration == Duration.zero,
              builder: (context) => Padding(
                padding: EdgeInsets.only(top: compactMode ? 6 : 8),
                child: Text(
                  i18n.tr('set_duration_first'),
                  textAlign: compactMode ? TextAlign.center : null,
                  style: TextStyle(color: cs.error, fontSize: 12),
                ),
              ),
            ),
          ],
        ),
      );

      if (compactMode) {
        return _buildCompactSheetFrame(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: sectionChildren,
          ),
          footer: confirmControls,
        );
      }
      return _TimerPanelCard(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ...sectionChildren,
              const SizedBox(height: 14),
              confirmControls,
            ],
          ),
        ),
      );
    }

    final compactContent = LayoutBuilder(
      builder: (context, constraints) {
        final compactHeight = constraints.maxHeight.isFinite
            ? math.min(kTimerCompactPanelHeight, constraints.maxHeight)
            : kTimerCompactPanelHeight;

        return SizedBox(
          key: const ValueKey('timer_compact_panel'),
          height: compactHeight,
          child: _TimerPanelCard(
            elevated: true,
            border: Border.all(
              color: appOverlayBorderColor(
                cs,
                AppDesignTokens.of(context),
                elevated: true,
              ),
            ),
            child: AppMenuContentTransition(
              primary: buildConfiguratorSection(compactMode: true),
              secondary: showCompactDetail
                  ? ColoredBox(
                      color: appFloatingSurfaceColor(cs),
                      child: _buildCompactDetailPage(
                        context: context,
                        i18n: i18n,
                        timer: timer,
                        timerState: timerSlice,
                        cs: cs,
                        timerExpired: timerExpired,
                        timerWaitingTrigger: timerWaitingTrigger,
                        timerConfigured: timerConfigured,
                        pickAutoResumeTime: pickAutoResumeTime,
                        autoResumeAt: autoResumeCountdownTarget,
                      ),
                    )
                  : null,
            ),
          ),
        );
      },
    );

    final timerTopInset = widget.showHeader
        ? AppPageHeaderMetrics.contentTopInset(context)
        : 0.0;
    final tokens = AppDesignTokens.of(context);
    final safePadding = MediaQuery.paddingOf(context);

    final content = showCompactOnly
        ? compactContent
        : PageHeaderInset(
            topInset: timerTopInset,
            child: Stack(
              children: [
                AppPageContentTransition(
                  child: ListView(
                    padding: EdgeInsets.fromLTRB(
                      16 + safePadding.left,
                      widget.showHeader ? timerTopInset : 6,
                      16 + safePadding.right,
                      safePadding.bottom + MobileOverlayInset.of(context) + 24,
                    ),
                    physics: const ClampingScrollPhysics(),
                    children: [
                      Center(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: tokens.compactContentMaxWidth,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  if (timerActive || timerWaitingTrigger) ...[
                                    Consumer(
                                      builder: (context, ref, _) {
                                        final remaining =
                                            ref.watch(
                                              timerStateProvider.select(
                                                (state) => state.value?.remaining,
                                              ),
                                            ) ??
                                            ref
                                                .read(timerFacadeProvider)
                                                .state
                                                .remaining;
                                        final duration =
                                            remaining ?? timerSlice.duration;
                                        if (duration != null) {
                                          return _TimerSummaryChip(
                                            icon: Icons.timer_rounded,
                                            text: _fmtDuration(duration),
                                          );
                                        }
                                        return ValueListenableBuilder<Duration>(
                                          valueListenable: _durationDraft,
                                          builder: (_, draft, _) =>
                                              _TimerSummaryChip(
                                                icon: Icons.timer_rounded,
                                                text: _fmtDuration(draft),
                                              ),
                                        );
                                      },
                                    ),
                                    _TimerSummaryChip(
                                      icon: summaryMode == TimerMode.manual
                                          ? Icons.play_arrow_rounded
                                          : Icons.sensors_rounded,
                                      text: draftModeTitle,
                                    ),
                                  ],
                                ],
                              ),
                              if (timerActive || timerWaitingTrigger)
                                const SizedBox(height: 14),
                              AppDeferredFade(
                                visible:
                                    timerActive ||
                                    timerExpired ||
                                    timerWaitingTrigger,
                                child: Column(
                                  children: [
                                    _CountdownCard(
                                      timerState: timerSlice,
                                      timerExpired: timerExpired,
                                      waitingTrigger: timerWaitingTrigger,
                                      fmtDuration: _fmtDuration,
                                      cs: cs,
                                      autoResumeAt: autoResumeCountdownTarget,
                                    ),
                                    const SizedBox(height: 16),
                                  ],
                                ),
                              ),
                              if (defaultTargetPlatform !=
                                  TargetPlatform.windows)
                                AppDeferredFade(
                                  visible:
                                      timerConfigured ||
                                      timerSlice.autoResumeEnabled,
                                  child: Column(
                                    children: [
                                      buildReliabilityCard(),
                                      const SizedBox(height: 16),
                                    ],
                                  ),
                                ),
                              AppDeferredFade(
                                visible: !timerActive && !timerWaitingTrigger,
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    buildConfiguratorSection(
                                      compactMode: false,
                                    ),
                                    const SizedBox(height: 14),
                                  ],
                                ),
                              ),
                              AppDeferredFade(
                                visible: timerConfigured,
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    AppSecondaryButton(
                                      isDestructive: true,
                                      onPressed: () {
                                        AppInteractionFeedback.trigger(
                                          AppInteractionFeedbackType
                                              .destructive,
                                        );
                                        timer.cancelTimer();
                                      },
                                      icon: Icons.stop_circle_outlined,
                                      label: i18n.tr('cancel_timer'),
                                    ),
                                    const SizedBox(height: 14),
                                  ],
                                ),
                              ),
                              AppDeferredFade(
                                visible: timerConfigured,
                                child: _TimerPanelCard(
                                  child: Theme(
                                    data: AppEntryInkWell.entryTheme(context),
                                    child: ListTileTheme.merge(
                                      shape: const RoundedRectangleBorder(),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          SwitchListTile(
                                            title: Text(
                                              i18n.tr(
                                                'auto_resume_after_timer',
                                              ),
                                            ),
                                            subtitle: Text(
                                              i18n.tr('auto_resume_subtitle'),
                                            ),
                                            secondary: const Icon(
                                              Icons.restore_rounded,
                                            ),
                                            value: timerSlice.autoResumeEnabled,
                                            onChanged: (value) {
                                              AppInteractionFeedback.trigger(
                                                AppInteractionFeedbackType
                                                    .selection,
                                              );
                                              unawaited(
                                                _setAutoResumeWithCapabilityCheck(
                                                  timer,
                                                  enabled: value,
                                                  hour:
                                                      timerSlice.autoResumeHour,
                                                  minute: timerSlice
                                                      .autoResumeMinute,
                                                  promptForCapability:
                                                      value &&
                                                      !timerSlice
                                                          .autoResumeEnabled,
                                                ),
                                              );
                                            },
                                          ),
                                          AppDeferredFade(
                                            visible:
                                                timerSlice.autoResumeEnabled,
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                Divider(
                                                  height: 1,
                                                  color: appOverlayBorderColor(
                                                    Theme.of(
                                                      context,
                                                    ).colorScheme,
                                                    AppDesignTokens.of(context),
                                                  ),
                                                ),
                                                ListTile(
                                                  leading: const Icon(
                                                    Icons.alarm_rounded,
                                                  ),
                                                  title: Text(
                                                    i18n.tr('resume_time', {
                                                      'time': _fmtClockTime(
                                                        timerSlice
                                                            .autoResumeHour,
                                                        timerSlice
                                                            .autoResumeMinute,
                                                      ),
                                                    }),
                                                    style: const TextStyle(
                                                      fontFeatures: [
                                                        FontFeature.tabularFigures(),
                                                      ],
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                                  ),
                                                  subtitle: Text(
                                                    i18n.tr(
                                                      'tap_choose_resume_time',
                                                    ),
                                                  ),
                                                  trailing: const Icon(
                                                    Icons.chevron_right_rounded,
                                                  ),
                                                  onTap: () async {
                                                    final picked =
                                                        await showAutoResumeTimePicker();
                                                    if (picked != null) {
                                                      timer.setAutoResume(
                                                        timerSlice
                                                            .autoResumeEnabled,
                                                        picked.hour,
                                                        picked.minute,
                                                      );
                                                    }
                                                  },
                                                ),
                                              ],
                                            ),
                                          ),
                                          AppDeferredFade(
                                            visible: !timerExpired,
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                Divider(
                                                  height: 1,
                                                  color: appOverlayBorderColor(
                                                    Theme.of(
                                                      context,
                                                    ).colorScheme,
                                                    AppDesignTokens.of(context),
                                                  ),
                                                ),
                                                SwitchListTile(
                                                  title: Text(
                                                    i18n.tr(
                                                      'stop_after_current_track',
                                                    ),
                                                  ),
                                                  subtitle: Text(
                                                    i18n.tr(
                                                      'stop_after_current_track_subtitle',
                                                    ),
                                                  ),
                                                  secondary: const Icon(
                                                    Icons.music_note_rounded,
                                                  ),
                                                  value: timerSlice
                                                      .stopAfterCurrentTrack,
                                                  onChanged: (value) {
                                                    AppInteractionFeedback.trigger(
                                                      AppInteractionFeedbackType
                                                          .selection,
                                                    );
                                                    timer
                                                        .setStopAfterCurrentTrack(
                                                          value,
                                                        );
                                                  },
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              AppDeferredFade(
                                visible: !timerConfigured,
                                child: Center(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 28,
                                    ),
                                    child: _TimerSummaryChip(
                                      icon: Icons.info_outline_rounded,
                                      text: i18n.tr(
                                        'set_timer_to_enable_auto_resume',
                                      ),
                                      allowWrap: true,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ).withWindowsSmoothScroll(),
                ),
                if (widget.showHeader)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: TopPageHeader(
                      icon: Icons.timer_rounded,
                      title: i18n.tr('timer_title'),
                    ),
                  ),
              ],
            ),
          );

    if (widget.useSafeArea) {
      return SafeArea(
        top: !widget.showHeader || showCompactOnly,
        child: content,
      );
    }
    return content;
  }
}
