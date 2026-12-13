part of 'settings_tab.dart';

List<Widget> _buildSettingsPlaybackSection({
  required AppLanguageProvider i18n,
  required SettingsRepository settings,
  required SettingsCommandController settingsController,
  required ColorScheme cs,
}) {
  final isNotWindows = defaultTargetPlatform != TargetPlatform.windows;
  return <Widget>[
    _SettingsSectionCard(
      title: i18n.tr('settings_group_playback_behavior'),
      children: [
        _settingsSwitchTile(
          key: const ValueKey<String>('allow_video_playback_switch'),
          title: i18n.tr('allow_video_playback'),
          icon: Icons.videocam_rounded,
          iconColor: cs.primary,
          select: (s) => s?.allowVideoPlayback ?? true,
          onSave: settings.setAllowVideoPlayback,
          contentPadding: null,
        ),
        _settingsSwitchTile(
          title: i18n.tr('asmr_playback_cache'),
          icon: Icons.cached_rounded,
          iconColor: cs.primary,
          select: (s) => s?.asmrPlaybackCacheEnabled ?? true,
          onSave: settings.setAsmrPlaybackCacheEnabled,
          contentPadding: null,
        ),
        _settingsSwitchTile(
          key: const ValueKey<String>('private_playback_switch'),
          title: i18n.tr('private_playback'),
          subtitle: i18n.tr('private_playback_desc'),
          icon: Icons.visibility_off_outlined,
          iconColor: cs.primary,
          select: (s) => s?.privatePlayback ?? false,
          onSave: settingsController.setPrivatePlayback,
          retryOnFailure: true,
          contentPadding: null,
        ),
        _settingsSwitchTile(
          title: i18n.tr('record_playback_progress'),
          icon: Icons.history_rounded,
          iconColor: cs.primary,
          select: (s) => s?.recordPlaybackProgress ?? true,
          onSave: settings.setRecordPlaybackProgress,
          contentPadding: null,
        ),
        if (isNotWindows)
          _settingsDropdownTile<SleepModeAutoTrigger>(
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
        _settingsSwitchTile(
          key: const ValueKey<String>('headphones_only_switch'),
          title: i18n.tr('headphones_only'),
          subtitle: i18n.tr(
            isNotWindows ? 'headphones_only_android_desc' : 'headphones_only_desc',
          ),
          icon: Icons.headphones_rounded,
          iconColor: cs.primary,
          select: (s) => s?.headphonesOnly ?? false,
          onSave: settingsController.setHeadphonesOnly,
          retryOnFailure: true,
          contentPadding: null,
        ),
        _settingsDropdownTile<AudioDeviceDisconnectBehavior>(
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
          _settingsDropdownTile<AudioFocusStrategy>(
            title: i18n.tr('audio_focus_strategy'),
            icon: Icons.multitrack_audio_rounded,
            iconColor: cs.primary,
            select: (s) =>
                s?.audioFocusStrategy ?? AudioFocusStrategy.standard,
            values: AudioFocusStrategy.values,
            labelFor: (v) => i18n.tr('audio_focus_strategy_${v.name}'),
            onSave: settingsController.setAudioFocusStrategy,
            retryOnFailure: true,
          ),
          _settingsDropdownTile<TransientAudioFocusLossBehavior>(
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
          _settingsDropdownTile<InterruptionResumeBehavior>(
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
