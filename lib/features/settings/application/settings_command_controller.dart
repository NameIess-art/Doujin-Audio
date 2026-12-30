import 'package:flutter/foundation.dart' show VoidCallback;

import '../../library/application/cover_image_cache_policy.dart';
import '../../library/application/library_facade.dart';
import '../../player/application/playback_facade.dart';
import '../../player/domain/audio_effects.dart';
import 'settings_repository.dart';
import 'settings_state.dart';
import '../../../core/cache/app_cache_service.dart';
import '../../../core/platform/windows_desktop_service.dart';

export '../../../core/platform/windows_audio_output_device.dart';

const Duration windowsAudioOutputTimeout =
    WindowsDesktopService.audioOutputTimeout;

Future<List<WindowsAudioOutputDevice>> listWindowsAudioOutputs() =>
    WindowsDesktopService.instance.listAudioOutputs();

/// Applies settings whose changes require cross-service coordination.
final class SettingsCommandController {
  const SettingsCommandController({
    required SettingsRepository settings,
    required PlaybackFacade playback,
    LibraryFacade? library,
    Future<int> Function()? clearApplicationCacheFiles,
    Future<void> Function()? clearBrowseCaches,
    Future<void> Function()? waitForRuntime,
    VoidCallback? clearImageCache,
  }) : _settings = settings,
       _playback = playback,
       _library = library,
       _clearBrowseCaches = clearBrowseCaches,
       _waitForRuntime = waitForRuntime,
       _clearImageCache = clearImageCache,
       _clearApplicationCacheFiles =
           clearApplicationCacheFiles ?? AppCacheService.clearTemporaryCaches;

  final SettingsRepository _settings;
  final PlaybackFacade _playback;
  final LibraryFacade? _library;
  final Future<int> Function() _clearApplicationCacheFiles;
  final Future<void> Function()? _clearBrowseCaches;
  final Future<void> Function()? _waitForRuntime;
  final VoidCallback? _clearImageCache;

  SettingsRepository get settings => _settings;

  Future<void> togglePlaylistSessionsPinned(Iterable<String> sessionIds) =>
      _settings.togglePlaylistSessionsPinned(sessionIds);

  Future<void> setCoverImageResolution(CoverImageResolution resolution) =>
      _settings.setCoverImageResolution(
        resolution,
        afterSave: () async =>
            applyCoverImageCachePolicy(resolution, clear: true),
      );

  Future<void> setAudioWaveformEnabled(bool enabled) =>
      _settings.setAudioWaveformEnabled(enabled);

  Future<void> setPreferEmbeddedCover(bool enabled) =>
      _settings.setPreferEmbeddedCover(
        enabled,
        afterSave: () async => _library?.invalidateCoverArtwork(),
      );

  Future<void> setMaxCacheBytes(int bytes) async {
    await _waitForRuntime?.call();
    final normalized = bytes <= 0
        ? AppCacheService.defaultMaxCacheBytes
        : bytes;
    await _settings.setMaxCacheBytes(
      normalized,
      afterSave: () => AppCacheService.setMaxCacheBytes(normalized),
    );
  }

  Future<int> clearApplicationCache() async {
    await _waitForRuntime?.call();
    await _clearBrowseCaches?.call();
    final covers = _library?.coverArtworkCacheService;
    final deletedBytes = covers == null
        ? await _clearApplicationCacheFiles()
        : await covers.clearPersistentCache(
            clearTemporaryCaches: _clearApplicationCacheFiles,
          );
    applyCoverImageCachePolicy(_settings.coverImageResolution, clear: true);
    _clearImageCache?.call();
    await _library?.invalidateCoverArtwork();
    return deletedBytes;
  }

  Future<void> setHeadphonesOnly(bool enabled) => _settings.setHeadphonesOnly(
    enabled,
    afterSave: syncNativePlaybackBehavior,
  );

  Future<void> setPrivatePlayback(bool enabled) => _settings.setPrivatePlayback(
    enabled,
    afterSave: syncNativePlaybackBehavior,
  );

  Future<void> setAudioDeviceDisconnectBehavior(
    AudioDeviceDisconnectBehavior behavior,
  ) => _settings.setAudioDeviceDisconnectBehavior(
    behavior,
    afterSave: syncNativePlaybackBehavior,
  );

  Future<void> setAudioFocusStrategy(AudioFocusStrategy strategy) => _settings
      .setAudioFocusStrategy(strategy, afterSave: syncNativePlaybackBehavior);

  Future<void> setTransientAudioFocusLossBehavior(
    TransientAudioFocusLossBehavior behavior,
  ) => _settings.setTransientAudioFocusLossBehavior(
    behavior,
    afterSave: syncNativePlaybackBehavior,
  );

  Future<void> setInterruptionResumeBehavior(
    InterruptionResumeBehavior behavior,
  ) => _settings.setInterruptionResumeBehavior(
    behavior,
    afterSave: syncNativePlaybackBehavior,
  );

  Future<void> setSoftTransitionFadeEnabled(bool enabled) =>
      _settings.setSoftTransitionFadeEnabled(
        enabled,
        afterSave: syncNativePlaybackBehavior,
      );

  Future<void> setResumeOnHeadphoneReconnect(bool enabled) =>
      _settings.setResumeOnHeadphoneReconnect(
        enabled,
        afterSave: syncNativePlaybackBehavior,
      );

  Future<void> setWindowsAudioOutputDeviceId(String? deviceId) =>
      _settings.setWindowsAudioOutputDeviceId(
        deviceId,
        afterSave: syncNativePlaybackBehavior,
      );

  Future<void> syncNativePlaybackBehavior() async {
    final result = await _playback.nativeRepository.setPlaybackBehavior(
      privatePlayback: _settings.privatePlayback,
      headphonesOnly: _settings.headphonesOnly,
      pauseOnAudioDeviceDisconnect:
          _settings.audioDeviceDisconnectBehavior ==
          AudioDeviceDisconnectBehavior.pause,
      requestAudioFocus:
          _settings.audioFocusStrategy == AudioFocusStrategy.standard,
      pauseOnTransientAudioFocusLoss:
          _settings.transientAudioFocusLossBehavior ==
          TransientAudioFocusLossBehavior.pause,
      resumeAfterTransientAudioFocusGain:
          _settings.interruptionResumeBehavior ==
          InterruptionResumeBehavior.resume,
      softTransitionFade: _settings.softTransitionFadeEnabled,
      resumeOnHeadphoneReconnect: _settings.resumeOnHeadphoneReconnect,
      audioOutputDeviceId: _settings.windowsAudioOutputDeviceId,
    );
    if (result.isFailure) {
      throw StateError(
        'Unable to apply playback behavior: ${result.errorOrNull}',
      );
    }
  }

  Future<void> saveCustomEqPreset(
    String name,
    String sessionId, {
    DateTime? now,
  }) async {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) return;
    final session = _playback.sessionSnapshotById(sessionId);
    if (session == null) return;
    final timestamp = now ?? DateTime.now();
    await _settings.saveCustomEqPreset(
      EqPreset(
        id: 'custom_${timestamp.microsecondsSinceEpoch}',
        labelKey: trimmedName,
        bandLevels: Map<int, double>.unmodifiable(
          session.audioEffects.eqBandLevels,
        ),
      ),
    );
  }

  Future<void> deleteCustomEqPreset(String presetId) async {
    await _waitForRuntime?.call();
    await _settings.deleteCustomEqPreset(
      presetId,
      resetSessions: () async {
        final referencingSessionIds = _playback.sessions.values
            .where((session) => session.audioEffects.eqPresetId == presetId)
            .map((session) => session.id)
            .toList(growable: false);
        for (final sessionId in referencingSessionIds) {
          await _playback.applySessionEqPreset(
            sessionId,
            builtInEqPresets.first,
          );
        }
        return !_playback.sessions.values.any(
          (session) => session.audioEffects.eqPresetId == presetId,
        );
      },
    );
  }
}
