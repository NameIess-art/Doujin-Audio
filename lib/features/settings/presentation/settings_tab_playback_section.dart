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
        if (isNotWindows)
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
          subtitle: i18n.tr('private_playback_desc'),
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
          subtitle: i18n.tr('soft_transition_fade_desc'),
          icon: Icons.waves_rounded,
          iconColor: cs.primary,
          select: (s) => s?.softTransitionFadeEnabled ?? false,
          onSave: settingsController.setSoftTransitionFadeEnabled,
          retryOnFailure: true,
          contentPadding: null,
        ),
        _SettingsSwitchTile(
          title: i18n.tr('remember_work_effects'),
          subtitle: i18n.tr('remember_work_effects_desc'),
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
        if (isNotWindows) ...[
          _SettingsSwitchTile(
            title: i18n.tr('resume_on_headphone_reconnect'),
            subtitle: i18n.tr('resume_on_headphone_reconnect_desc'),
            icon: Icons.bluetooth_audio_rounded,
            iconColor: cs.primary,
            select: (s) => s?.resumeOnHeadphoneReconnect ?? false,
            onSave: settingsController.setResumeOnHeadphoneReconnect,
            retryOnFailure: true,
            contentPadding: null,
          ),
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
