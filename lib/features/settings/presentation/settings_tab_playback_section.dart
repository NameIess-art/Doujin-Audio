part of 'settings_tab.dart';

List<_SettingsSectionCard> _buildSettingsPlaybackSection({
  required TargetPlatform platform,
  required AppLanguageProvider i18n,
  required SettingsRepository settings,
  required SettingsCommandController settingsController,
  required ColorScheme cs,
}) {
  final isNotWindows = platform != TargetPlatform.windows;
  return [
    _SettingsSectionCard(
      title: i18n.tr('settings_group_playback_behavior'),
      children: [
        _SettingsSwitchTile(
          tileKey: const ValueKey<String>('allow_video_playback_switch'),
          title: i18n.tr('allow_video_playback'),
          icon: Icons.videocam_rounded,
          iconColor: cs.primary,
          select: (s) => s?.allowVideoPlayback ?? true,
          onSave: settings.setAllowVideoPlayback,
          contentPadding: null,
        ),
        _SettingsSwitchTile(
          title: i18n.tr('asmr_playback_cache'),
          icon: Icons.cached_rounded,
          iconColor: cs.primary,
          select: (s) => s?.asmrPlaybackCacheEnabled ?? true,
          onSave: settings.setAsmrPlaybackCacheEnabled,
          contentPadding: null,
        ),
        _SettingsSwitchTile(
          tileKey: const ValueKey<String>('private_playback_switch'),
          title: i18n.tr('private_playback'),
          icon: Icons.visibility_off_outlined,
          iconColor: cs.primary,
          select: (s) => s?.privatePlayback ?? false,
          onSave: settingsController.setPrivatePlayback,
          retryOnFailure: true,
          contentPadding: null,
        ),
        _SettingsSwitchTile(
          title: i18n.tr('record_playback_progress'),
          icon: Icons.history_rounded,
          iconColor: cs.primary,
          select: (s) => s?.recordPlaybackProgress ?? true,
          onSave: settings.setRecordPlaybackProgress,
          contentPadding: null,
        ),
        _SettingsDropdownTile<int>(
          title: i18n.tr('timer_fade_out_duration'),
          icon: Icons.trending_down_rounded,
          iconColor: cs.primary,
          select: (s) => s?.timerFadeOutDurationSeconds ?? 30,
          values: const <int>[30, 60, 180, 300],
          labelFor: (seconds) => i18n.tr('timer_fade_out_${seconds}s'),
          onSave: settings.setTimerFadeOutDurationSeconds,
        ),
        _SettingsSwitchTile(
          title: i18n.tr('soft_transition_fade'),
          icon: Icons.waves_rounded,
          iconColor: cs.primary,
          select: (s) => s?.softTransitionFadeEnabled ?? false,
          onSave: settingsController.setSoftTransitionFadeEnabled,
          retryOnFailure: true,
          contentPadding: null,
        ),
        _SettingsSwitchTile(
          title: i18n.tr('remember_work_effects'),
          icon: Icons.tune_rounded,
          iconColor: cs.primary,
          select: (s) => s?.rememberWorkEffectsEnabled ?? false,
          onSave: settings.setRememberWorkEffectsEnabled,
          contentPadding: null,
        ),
        if (isNotWindows)
          _SettingsDropdownTile<SleepModeAutoTrigger>(
            title: i18n.tr('sleep_mode_auto_trigger'),
            icon: Icons.bedtime_outlined,
            iconColor: cs.primary,
            select: (s) =>
                s?.sleepModeAutoTrigger ?? SleepModeAutoTrigger.manual,
            values: SleepModeAutoTrigger.values,
            labelFor: (v) => i18n.tr('sleep_mode_auto_trigger_${v.name}'),
            onSave: settings.setSleepModeAutoTrigger,
          ),
      ],
    ),
    _SettingsSectionCard(
      title: i18n.tr('settings_group_audio_recovery'),
      children: [
        if (!isNotWindows)
          _WindowsAudioOutputDeviceTile(
            i18n: i18n,
            settingsController: settingsController,
            iconColor: cs.primary,
          ),
        _SettingsSwitchTile(
          tileKey: const ValueKey<String>('headphones_only_switch'),
          title: i18n.tr('headphones_only'),
          icon: Icons.headphones_rounded,
          iconColor: cs.primary,
          select: (s) => s?.headphonesOnly ?? false,
          onSave: settingsController.setHeadphonesOnly,
          retryOnFailure: true,
          contentPadding: null,
        ),
        _SettingsDropdownTile<AudioDeviceDisconnectBehavior>(
          title: i18n.tr('audio_device_disconnect_behavior'),
          icon: Icons.headset_off_rounded,
          iconColor: cs.primary,
          select: (s) => s?.headphonesOnly == true
              ? AudioDeviceDisconnectBehavior.pause
              : s?.audioDeviceDisconnectBehavior ??
                    AudioDeviceDisconnectBehavior.pause,
          enabledWhen: (s) => s?.headphonesOnly != true,
          values: AudioDeviceDisconnectBehavior.values,
          labelFor: (v) => i18n.tr('audio_device_disconnect_${v.name}'),
          onSave: settingsController.setAudioDeviceDisconnectBehavior,
          retryOnFailure: true,
        ),
        _SettingsSwitchTile(
          tileKey: const ValueKey<String>(
            'resume_on_headphone_reconnect_switch',
          ),
          title: i18n.tr('resume_on_headphone_reconnect'),
          icon: Icons.bluetooth_audio_rounded,
          iconColor: cs.primary,
          select: (s) => s?.resumeOnHeadphoneReconnect ?? false,
          onSave: settingsController.setResumeOnHeadphoneReconnect,
          retryOnFailure: true,
          contentPadding: null,
        ),
        if (isNotWindows) ...[
          _SettingsDropdownTile<AudioFocusStrategy>(
            title: i18n.tr('audio_focus_strategy'),
            icon: Icons.multitrack_audio_rounded,
            iconColor: cs.primary,
            select: (s) => s?.audioFocusStrategy ?? AudioFocusStrategy.standard,
            values: AudioFocusStrategy.values,
            labelFor: (v) => i18n.tr('audio_focus_strategy_${v.name}'),
            onSave: settingsController.setAudioFocusStrategy,
            retryOnFailure: true,
          ),
          _SettingsDropdownTile<TransientAudioFocusLossBehavior>(
            title: i18n.tr('transient_audio_focus_loss_behavior'),
            icon: Icons.volume_down_rounded,
            iconColor: cs.primary,
            select: (s) =>
                s?.transientAudioFocusLossBehavior ??
                TransientAudioFocusLossBehavior.duck,
            values: TransientAudioFocusLossBehavior.values,
            labelFor: (v) => i18n.tr('transient_audio_focus_loss_${v.name}'),
            onSave: settingsController.setTransientAudioFocusLossBehavior,
            retryOnFailure: true,
          ),
          _SettingsDropdownTile<InterruptionResumeBehavior>(
            title: i18n.tr('interruption_resume_behavior'),
            icon: Icons.phone_in_talk_rounded,
            iconColor: cs.primary,
            select: (s) =>
                s?.interruptionResumeBehavior ??
                InterruptionResumeBehavior.resume,
            values: InterruptionResumeBehavior.values,
            labelFor: (v) => i18n.tr('interruption_resume_${v.name}'),
            onSave: settingsController.setInterruptionResumeBehavior,
            retryOnFailure: true,
          ),
        ],
      ],
    ),
  ];
}

// The picker owns its deadline so closing it or refreshing cancels the timer
// even if CoreAudio never answers the underlying channel call.
final _audioOutputPickerProvider = FutureProvider.autoDispose<List<WindowsAudioOutputDevice>>(
  (ref) {
    final devices = ref.watch(windowsAudioOutputsProvider.future);
    final deadline = Completer<List<WindowsAudioOutputDevice>>();
    final timer = Timer(windowsAudioOutputTimeout, () {
      deadline.completeError(TimeoutException('Audio output enumeration timed out'));
    });
    ref.onDispose(timer.cancel);
    return Future.any([devices, deadline.future]).whenComplete(timer.cancel);
  },
  retry: (_, _) => null,
);

class _WindowsAudioOutputDeviceTile extends ConsumerWidget {
  const _WindowsAudioOutputDeviceTile({
    required this.i18n,
    required this.settingsController,
    required this.iconColor,
  });

  final AppLanguageProvider i18n;
  final SettingsCommandController settingsController;
  final Color iconColor;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selectedId = ref.watch(
      settingsStateProvider.select((s) => s.value?.windowsAudioOutputDeviceId),
    );
    final devicesAsync = ref.watch(_audioOutputPickerProvider);
    final devices = devicesAsync.value ?? const <WindowsAudioOutputDevice>[];
    final matched = selectedId == null
        ? null
        : devices.where((d) => d.id == selectedId).firstOrNull;

    final String subtitleText;
    if (devicesAsync.hasError) {
      subtitleText = i18n.tr('windows_audio_output_error');
    } else if (selectedId == null) {
      subtitleText = i18n.tr('windows_audio_output_system_default');
    } else if (matched != null) {
      subtitleText = matched.name;
    } else if (devicesAsync.isLoading) {
      subtitleText = i18n.tr('windows_audio_output_device_desc');
    } else {
      subtitleText = i18n.tr('windows_audio_output_unavailable');
    }

    return AppEntryInkWell(
      borderRadius: BorderRadius.circular(
        AppDesignTokens.of(context).radiusCard,
      ),
      onTap: () => _showOutputDeviceDialog(context, ref),
      child: ListTile(
        key: const ValueKey<String>('windows_audio_output_device_tile'),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(
            AppDesignTokens.of(context).radiusCard,
          ),
        ),
        leading: _settingsIcon(Icons.speaker_group_rounded, iconColor),
        title: _settingsTitle(i18n.tr('windows_audio_output_device')),
        subtitle: Text(
          subtitleText,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Icon(
          Icons.chevron_right_rounded,
          size: AppControlMetrics.standardIconSize,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Future<void> _showOutputDeviceDialog(
    BuildContext context,
    WidgetRef ref,
  ) async {
    ref.invalidate(windowsAudioOutputsProvider);
    await showAppDialog<void>(
      context: context,
      maxWidth: AppModalWidth.standard,
      builder: (dialogContext) => _WindowsAudioOutputDeviceDialog(
        i18n: i18n,
        settingsController: settingsController,
      ),
    );
  }
}

class _WindowsAudioOutputDeviceDialog extends ConsumerStatefulWidget {
  const _WindowsAudioOutputDeviceDialog({
    required this.i18n,
    required this.settingsController,
  });

  final AppLanguageProvider i18n;
  final SettingsCommandController settingsController;

  @override
  ConsumerState<_WindowsAudioOutputDeviceDialog> createState() =>
      _WindowsAudioOutputDeviceDialogState();
}

class _WindowsAudioOutputDeviceDialogState
    extends ConsumerState<_WindowsAudioOutputDeviceDialog> {
  bool _saving = false;

  Future<void> _selectDevice(String? deviceId) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final saved = await _saveSettingsSwitch(
        context,
        () => widget.settingsController.setWindowsAudioOutputDeviceId(deviceId),
        retryOnFailure: true,
      );
      if (saved && mounted && readAppRoute(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = widget.i18n;
    final cs = Theme.of(context).colorScheme;
    final selectedId = ref.watch(
      settingsStateProvider.select((s) => s.value?.windowsAudioOutputDeviceId),
    );
    final devicesAsync = ref.watch(_audioOutputPickerProvider);
    final devices = devicesAsync.value ?? const <WindowsAudioOutputDevice>[];
    final hasSelectedInList =
        selectedId == null || devices.any((d) => d.id == selectedId);

    Widget buildOption({
      required Key key,
      required String title,
      String? subtitle,
      required IconData icon,
      required bool selected,
      required VoidCallback onTap,
    }) {
      return AppEntryInkWell(
        key: key,
        borderRadius: BorderRadius.circular(
          AppDesignTokens.of(context).radiusCard,
        ),
        onTap: _saving ? null : onTap,
        child: ListTile(
          enabled: !_saving,
          contentPadding: AppControlMetrics.modalTilePadding,
          minTileHeight: AppControlMetrics.modalTileMinHeight(
            Theme.of(context).platform,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(
              AppDesignTokens.of(context).radiusCard,
            ),
          ),
          selected: selected,
          selectedTileColor: cs.primaryContainer.withValues(alpha: 0.35),
          leading: Icon(
            icon,
            color: selected ? cs.primary : cs.onSurfaceVariant,
          ),
          title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: subtitle == null
              ? null
              : Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: selected
              ? Icon(Icons.check_rounded, color: cs.primary)
              : null,
        ),
      );
    }

    return AppDialog(
      title: i18n.tr('windows_audio_output_device'),
      icon: Icons.speaker_group_rounded,
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            i18n.tr('windows_audio_output_device_desc'),
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: AppSpacing.sm),
          buildOption(
            key: const ValueKey<String>('windows_audio_output_option_default'),
            title: i18n.tr('windows_audio_output_system_default'),
            icon: Icons.settings_suggest_rounded,
            selected: selectedId == null,
            onTap: () => unawaited(_selectDevice(null)),
          ),
          if (devicesAsync.isLoading && devices.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: Center(
                child: SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.4),
                ),
              ),
            )
          else if (devicesAsync.hasError || devices.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.sm,
              ),
              child: Text(
                i18n.tr(
                  devicesAsync.hasError
                      ? 'windows_audio_output_error'
                      : 'windows_audio_output_empty',
                ),
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            )
          else
            for (final device in devices) ...[
              const SizedBox(height: AppSpacing.xxs),
              buildOption(
                key: ValueKey<String>('windows_audio_output_${device.id}'),
                title: device.name,
                subtitle: [
                  if (device.isDefault)
                    i18n.tr('windows_audio_output_system_default_tag'),
                  if (device.isHeadphone)
                    i18n.tr('windows_audio_output_headphone_tag'),
                ].join(' · ').ifEmptyNull,
                icon: device.isHeadphone
                    ? Icons.headphones_rounded
                    : Icons.speaker_rounded,
                selected: selectedId == device.id,
                onTap: () => unawaited(_selectDevice(device.id)),
              ),
            ],
          if (!devicesAsync.isLoading && !devicesAsync.hasError && !hasSelectedInList) ...[
            const SizedBox(height: AppSpacing.sm),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
              child: Text(
                i18n.tr('windows_audio_output_unavailable'),
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: cs.error),
              ),
            ),
          ],
        ],
      ),
      actions: AppDialogActions(
        children: [
          AppSecondaryButton(
            onPressed: _saving
                ? null
                : () => ref.invalidate(windowsAudioOutputsProvider),
            label: i18n.tr('windows_audio_output_refresh'),
          ),
          AppPrimaryButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            label: i18n.tr('close'),
          ),
        ],
      ),
    );
  }
}

extension on String {
  String? get ifEmptyNull => isEmpty ? null : this;
}
