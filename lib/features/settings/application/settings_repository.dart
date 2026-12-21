import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/network/network_route_settings.dart';
import '../../asmr/domain/asmr_media_sources.dart';

import '../../../core/state/audio_state_slice.dart';
import '../../../core/app_language.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/media/search_query_utils.dart';
import '../../../core/ui/app_interaction_feedback_settings.dart';
import '../../asmr/domain/asmr_download.dart';
import '../../player/application/subtitle_model_store.dart';
import '../../player/domain/audio_effects.dart';
import '../../../core/cache/app_cache_service.dart';
import '../../../core/persistence/app_preferences.dart';
import 'settings_state.dart';

class SettingsRepository {
  SettingsRepository({
    this.onNetworkRouteChanged,
    this.onTranslationSettingsChanged,
    Future<String?> Function()? readProxyPassword,
    Future<void> Function(String?)? writeProxyPassword,
    Future<String?> Function()? readTranslationApiKey,
    Future<void> Function(String?)? writeTranslationApiKey,
  }) : _readProxyPassword = readProxyPassword ?? _readSecureProxyPassword,
       _writeProxyPassword = writeProxyPassword ?? _writeSecureProxyPassword,
       _readTranslationApiKey =
           readTranslationApiKey ?? _readSecureTranslationApiKey,
       _writeTranslationApiKey =
           writeTranslationApiKey ?? _writeSecureTranslationApiKey;

  static const proxyPasswordKey = 'network_proxy_password_v1';
  static const translationApiKey = 'translation_llm_api_key_v1';
  static Future<String?> _readSecureProxyPassword() =>
      const FlutterSecureStorage().read(key: proxyPasswordKey);
  static Future<void> _writeSecureProxyPassword(String? value) => value == null
      ? const FlutterSecureStorage().delete(key: proxyPasswordKey)
      : const FlutterSecureStorage().write(key: proxyPasswordKey, value: value);
  static Future<String?> _readSecureTranslationApiKey() =>
      const FlutterSecureStorage().read(key: translationApiKey);
  static Future<void> _writeSecureTranslationApiKey(String? value) =>
      value == null
      ? const FlutterSecureStorage().delete(key: translationApiKey)
      : const FlutterSecureStorage().write(
          key: translationApiKey,
          value: value,
        );
  final Future<void> Function(NetworkRouteSettings, String?)?
  onNetworkRouteChanged;
  FutureOr<void> Function(TranslationServiceSettings, String?)?
  onTranslationSettingsChanged;
  final Future<String?> Function() _readProxyPassword;
  final Future<void> Function(String?) _writeProxyPassword;
  final Future<String?> Function() _readTranslationApiKey;
  final Future<void> Function(String?) _writeTranslationApiKey;
  NetworkRouteSettings networkRouteSettings = const NetworkRouteSettings();
  TranslationServiceSettings translationSettings =
      const TranslationServiceSettings();
  String selectedAsrModelId = SubtitleModelStore.defaultAsrModelId;
  String asmrApiDomain = asmrApiDomains.first;

  static const _playbackSettingsKey = 'playback_settings_v1';
  bool autoCheckUpdates = false;
  ContentLanguagePreference dlsiteMetadataLanguage =
      ContentLanguagePreference.followPage;
  LibrarySortCriterion librarySortCriterion = LibrarySortCriterion.name;
  bool librarySortAscending = true;
  bool libraryGroupByLibrary = false;
  List<String> pinnedLibraryPaths = <String>[];
  List<String> librarySearchHistory = const <String>[];
  List<String> asmrSearchHistory = const <String>[];
  PlaylistSortCriterion playlistSortCriterion = PlaylistSortCriterion.name;
  bool playlistSortAscending = true;
  bool playlistGroupByLibrary = false;
  List<String> pinnedPlaylistSessionIds = <String>[];
  List<EqPreset> customEqPresets = const <EqPreset>[];
  int maxCacheBytes = AppCacheService.defaultMaxCacheBytes;
  bool asmrPlaybackCacheEnabled = true;
  bool recordPlaybackProgress = true;
  bool privatePlayback = false;
  bool headphonesOnly = false;
  bool allowVideoPlayback = true;
  bool hapticFeedbackEnabled = true;
  bool showLocalLibrary = true;
  bool showAsmrOne = true;
  bool showMyPage = true;
  WorkNameDisplay workNameDisplay = WorkNameDisplay.workTitle;
  WorkLibraryDisplayMode workLibraryDisplayMode = WorkLibraryDisplayMode.list;
  ListeningChartStyle listeningChartStyle = ListeningChartStyle.bar;
  StartupPage startupPage = StartupPage.library;
  CoverImageResolution coverImageResolution = CoverImageResolution.balanced;
  bool preferEmbeddedCover = false;
  bool audioWaveformEnabled = false;
  String? asmrDownloadDestinationRoot;
  AsmrDownloadConflictPolicy asmrDownloadConflictPolicy =
      AsmrDownloadConflictPolicy.overwrite;
  int asmrDownloadRetryCount = kDefaultAsmrDownloadRetryCount;
  int asmrDownloadThreadCount = kDefaultAsmrDownloadThreadCount;
  bool asmrDownloadSaveMetadata = true;
  bool asmrDownloadSaveCover = true;
  List<AsmrDownloadFolderNameField> asmrDownloadFolderNameFields =
      kDefaultAsmrDownloadFolderNameFields;
  AudioDeviceDisconnectBehavior audioDeviceDisconnectBehavior =
      AudioDeviceDisconnectBehavior.pause;
  AudioFocusStrategy audioFocusStrategy = AudioFocusStrategy.standard;
  TransientAudioFocusLossBehavior transientAudioFocusLossBehavior =
      TransientAudioFocusLossBehavior.duck;
  InterruptionResumeBehavior interruptionResumeBehavior =
      InterruptionResumeBehavior.resume;
  SleepModeAutoTrigger sleepModeAutoTrigger = SleepModeAutoTrigger.manual;
  bool reduceAnimations = false;
  final AudioStateSlice<SettingsState> slice = AudioStateSlice<SettingsState>(
    SettingsState(),
  );

  bool loadPersistedPresentationStateSync() {
    if (!AppPreferences.isInitialized || _activeQueueCount > 0) return false;
    _resetValues();
    final playback = AppPreferences.readJsonSync<Map<String, dynamic>>(
      _playbackSettingsKey,
      (value) => (value as Map<Object?, Object?>).map(
        (key, value) => MapEntry(key.toString(), value),
      ),
    );
    _applyPlaybackSettings(playback);
    syncSlice(isInitialized: true);
    return true;
  }

  Future<void> loadPersistedState({bool enforceCacheLimit = true}) =>
      _enqueue(() => _loadPersistedState(enforceCacheLimit: enforceCacheLimit));

  /// Applies async runtime side effects (cache cap, network route, translation
  /// credentials) for settings already parsed by [loadPersistedPresentationStateSync]
  /// without re-reading or re-decoding SharedPreferences JSON.
  Future<void> applyLoadedRuntimeSettings({bool enforceCacheLimit = true}) =>
      _enqueue(
        () => _applyRuntimeSettings(enforceCacheLimit: enforceCacheLimit),
      );

  Future<void> _loadPersistedState({bool enforceCacheLimit = true}) async {
    _resetValues();
    final playback = await AppPreferences.readJson<Map<String, dynamic>>(
      _playbackSettingsKey,
      (value) => (value as Map<Object?, Object?>).map(
        (key, value) => MapEntry(key.toString(), value),
      ),
    );
    _applyPlaybackSettings(playback);
    await _applyRuntimeSettings(enforceCacheLimit: enforceCacheLimit);
    syncSlice(isInitialized: true);
  }

  Future<void> _applyRuntimeSettings({required bool enforceCacheLimit}) async {
    await Future.wait<void>([
      AppCacheService.setMaxCacheBytes(
        maxCacheBytes,
        enforceImmediately: enforceCacheLimit,
      ),
      _applyNetworkRoute(),
      _applyTranslationSettings(),
    ]);
    syncSlice(isInitialized: true);
  }

  void _applyPlaybackSettings(Map<String, dynamic>? playback) {
    if (playback != null) {
      networkRouteSettings = NetworkRouteSettings.fromJson(
        playback['networkRouteSettings'],
      );
      translationSettings = TranslationServiceSettings.fromJson(
        playback['translationSettings'],
      );
      selectedAsrModelId = SubtitleModelStore.resolveAsrModel(
        playback['selectedAsrModelId'] as String?,
      ).id;
      if (asmrApiDomains.contains(playback['asmrApiDomain'])) {
        asmrApiDomain = playback['asmrApiDomain'] as String;
      }
      startupPage = StartupPage.values.firstWhere(
        (value) => value.name == playback['startupPage'],
        orElse: () => StartupPage.library,
      );
      // Older builds used "my" for the combined tab and stored its active page.
      if (startupPage == StartupPage.my &&
          playback['mySettingsPageMode'] == 'settings') {
        startupPage = StartupPage.settings;
      }
      autoCheckUpdates = playback['autoCheckUpdates'] as bool? ?? false;
      privatePlayback = playback['privatePlayback'] as bool? ?? false;
      headphonesOnly = playback['headphonesOnly'] as bool? ?? false;
      recordPlaybackProgress =
          playback['recordPlaybackProgress'] as bool? ?? true;
      allowVideoPlayback = playback['allowVideoPlayback'] as bool? ?? true;
      asmrPlaybackCacheEnabled =
          playback['asmrPlaybackCacheEnabled'] as bool? ?? true;
      hapticFeedbackEnabled =
          playback['hapticFeedbackEnabled'] as bool? ?? true;
      AppInteractionFeedbackSettings.hapticFeedbackEnabled =
          hapticFeedbackEnabled;
      showLocalLibrary = playback['showLocalLibrary'] as bool? ?? true;
      showAsmrOne = playback['showAsmrOne'] as bool? ?? true;
      showMyPage = playback['showMyPage'] as bool? ?? true;
      if (!showMyPage && startupPage == StartupPage.my) {
        startupPage = StartupPage.playlist;
      }
      workNameDisplay = WorkNameDisplay.values.firstWhere(
        (value) => value.name == playback['workNameDisplay'],
        orElse: () => WorkNameDisplay.workTitle,
      );
      workLibraryDisplayMode = WorkLibraryDisplayMode.values.firstWhere(
        (value) => value.name == playback['workLibraryDisplayMode'],
        orElse: () => WorkLibraryDisplayMode.list,
      );
      listeningChartStyle = ListeningChartStyle.values.firstWhere(
        (value) => value.name == playback['listeningChartStyle'],
        orElse: () => ListeningChartStyle.bar,
      );
      if (!showLocalLibrary && !showAsmrOne) {
        showLocalLibrary = true;
      }
      coverImageResolution = CoverImageResolution.values.firstWhere(
        (value) => value.name == playback['coverImageResolution'],
        orElse: () => CoverImageResolution.balanced,
      );
      audioWaveformEnabled =
          playback['audioWaveformEnabled'] as bool? ?? false;
      // Older builds stored this preference under the audio-only key.
      preferEmbeddedCover =
          playback['preferEmbeddedCover'] as bool? ??
          playback['preferEmbeddedAudioCover'] as bool? ??
          false;
      asmrDownloadDestinationRoot = _optionalString(
        playback['asmrDownloadDestinationRoot'],
      );
      asmrDownloadConflictPolicy = AsmrDownloadConflictPolicy.values.firstWhere(
        (value) => value.name == playback['asmrDownloadConflictPolicy'],
        orElse: () => AsmrDownloadConflictPolicy.overwrite,
      );
      asmrDownloadSaveMetadata =
          playback['asmrDownloadSaveMetadata'] as bool? ?? true;
      asmrDownloadSaveCover =
          playback['asmrDownloadSaveCover'] as bool? ?? true;
      asmrDownloadRetryCount = normalizeAsmrDownloadRetryCount(
        (playback['asmrDownloadRetryCount'] as num?)?.toInt() ??
            kDefaultAsmrDownloadRetryCount,
      );
      asmrDownloadThreadCount = normalizeAsmrDownloadThreadCount(
        (playback['asmrDownloadThreadCount'] as num?)?.toInt() ??
            kDefaultAsmrDownloadThreadCount,
      );
      asmrDownloadFolderNameFields = decodeAsmrDownloadFolderNameFields(
        playback['asmrDownloadFolderNameFields'],
      );
      audioDeviceDisconnectBehavior = AudioDeviceDisconnectBehavior.values
          .firstWhere(
            (value) => value.name == playback['audioDeviceDisconnectBehavior'],
            orElse: () => AudioDeviceDisconnectBehavior.pause,
          );
      audioFocusStrategy = AudioFocusStrategy.values.firstWhere(
        (value) => value.name == playback['audioFocusStrategy'],
        orElse: () => AudioFocusStrategy.standard,
      );
      transientAudioFocusLossBehavior = TransientAudioFocusLossBehavior.values
          .firstWhere(
            (value) =>
                value.name == playback['transientAudioFocusLossBehavior'],
            orElse: () => TransientAudioFocusLossBehavior.duck,
          );
      interruptionResumeBehavior = InterruptionResumeBehavior.values.firstWhere(
        (value) => value.name == playback['interruptionResumeBehavior'],
        orElse: () => InterruptionResumeBehavior.resume,
      );
      sleepModeAutoTrigger = SleepModeAutoTrigger.values.firstWhere(
        (value) => value.name == playback['sleepModeAutoTrigger'],
        orElse: () => SleepModeAutoTrigger.manual,
      );
      reduceAnimations = playback['reduceAnimations'] as bool? ?? false;
      dlsiteMetadataLanguage = ContentLanguagePreference.fromName(
        playback['dlsiteMetadataLanguage'],
      );
      librarySortCriterion = LibrarySortCriterion.values.firstWhere(
        (value) => value.name == playback['librarySortCriterion'],
        orElse: () => LibrarySortCriterion.name,
      );
      librarySortAscending = playback['librarySortAscending'] as bool? ?? true;
      libraryGroupByLibrary =
          playback['libraryGroupByLibrary'] as bool? ?? false;
      playlistSortCriterion = PlaylistSortCriterion.values.firstWhere(
        (value) => value.name == playback['playlistSortCriterion'],
        orElse: () => PlaylistSortCriterion.name,
      );
      playlistSortAscending =
          playback['playlistSortAscending'] as bool? ?? true;
      playlistGroupByLibrary =
          playback['playlistGroupByLibrary'] as bool? ?? false;
      final pinnedLibList = playback['pinnedLibraryPaths'];
      if (pinnedLibList is List) {
        pinnedLibraryPaths = pinnedLibList.map((e) => e.toString()).toList();
      } else {
        pinnedLibraryPaths = <String>[];
      }
      final pinnedList = playback['pinnedPlaylistSessionIds'];
      if (pinnedList is List) {
        pinnedPlaylistSessionIds = pinnedList.map((e) => e.toString()).toList();
      } else {
        pinnedPlaylistSessionIds = <String>[];
      }
      customEqPresets = _decodeEqPresets(playback['customEqPresets']);
      librarySearchHistory = _decodeSearchHistory(
        playback['librarySearchHistory'],
        legacy: playback['searchHistoryFormat'] != 2,
      );
      asmrSearchHistory = _decodeSearchHistory(
        playback['asmrSearchHistory'],
        legacy: playback['searchHistoryFormat'] != 2,
      );
      maxCacheBytes =
          (playback['maxCacheBytes'] as num?)?.toInt() ??
          AppCacheService.defaultMaxCacheBytes;
    }
  }

  Future<void> resetPersistedState() => _enqueue(_resetPersistedState);

  Future<void> _resetPersistedState() async {
    _resetValues();
    await Future.wait<void>([
      _applyNetworkRoute(),
      _applyTranslationSettings(hasResolvedSecret: true),
    ]);
    syncSlice();
  }

  Future<void> persist() async {
    final saved = await AppPreferences.writeJson(
      _playbackSettingsKey,
      <String, Object?>{
        'networkRouteSettings': networkRouteSettings.toJson(),
        'translationSettings': translationSettings.toJson(),
        'selectedAsrModelId': selectedAsrModelId,
        'asmrApiDomain': asmrApiDomain,
        'startupPage': startupPage.name,
        'autoCheckUpdates': autoCheckUpdates,
        'recordPlaybackProgress': recordPlaybackProgress,
        'privatePlayback': privatePlayback,
        'headphonesOnly': headphonesOnly,
        'allowVideoPlayback': allowVideoPlayback,
        'asmrPlaybackCacheEnabled': asmrPlaybackCacheEnabled,
        'hapticFeedbackEnabled': hapticFeedbackEnabled,
        'showLocalLibrary': showLocalLibrary,
        'showAsmrOne': showAsmrOne,
        'showMyPage': showMyPage,
        'workNameDisplay': workNameDisplay.name,
        'workLibraryDisplayMode': workLibraryDisplayMode.name,
        'listeningChartStyle': listeningChartStyle.name,
        'coverImageResolution': coverImageResolution.name,
        'preferEmbeddedCover': preferEmbeddedCover,
        'audioWaveformEnabled': audioWaveformEnabled,
        'asmrDownloadDestinationRoot': asmrDownloadDestinationRoot,
        'asmrDownloadConflictPolicy': asmrDownloadConflictPolicy.name,
        'asmrDownloadRetryCount': asmrDownloadRetryCount,
        'asmrDownloadThreadCount': asmrDownloadThreadCount,
        'asmrDownloadSaveMetadata': asmrDownloadSaveMetadata,
        'asmrDownloadSaveCover': asmrDownloadSaveCover,
        'asmrDownloadFolderNameFields': asmrDownloadFolderNameFields
            .map((field) => field.name)
            .toList(growable: false),
        'dlsiteMetadataLanguage': dlsiteMetadataLanguage.name,
        'librarySortCriterion': librarySortCriterion.name,
        'librarySortAscending': librarySortAscending,
        'libraryGroupByLibrary': libraryGroupByLibrary,
        'pinnedLibraryPaths': pinnedLibraryPaths,
        'searchHistoryFormat': 2,
        'librarySearchHistory': librarySearchHistory,
        'asmrSearchHistory': asmrSearchHistory,
        'playlistSortCriterion': playlistSortCriterion.name,
        'playlistSortAscending': playlistSortAscending,
        'playlistGroupByLibrary': playlistGroupByLibrary,
        'pinnedPlaylistSessionIds': pinnedPlaylistSessionIds,
        'customEqPresets': customEqPresets
            .map((preset) => preset.toJson())
            .toList(growable: false),
        'maxCacheBytes': maxCacheBytes,
        'audioDeviceDisconnectBehavior': audioDeviceDisconnectBehavior.name,
        'audioFocusStrategy': audioFocusStrategy.name,
        'transientAudioFocusLossBehavior': transientAudioFocusLossBehavior.name,
        'interruptionResumeBehavior': interruptionResumeBehavior.name,
        'reduceAnimations': reduceAnimations,
        'sleepModeAutoTrigger': sleepModeAutoTrigger.name,
      },
    );
    if (!saved) throw StateError('settings_write_failed');
  }

  Future<void> _applyNetworkRoute({
    String? resolvedSecret,
    bool hasResolvedSecret = false,
  }) async {
    String? secret = hasResolvedSecret ? resolvedSecret : null;
    if (!hasResolvedSecret && networkRouteSettings.proxyPasswordConfigured) {
      try {
        secret = await _readProxyPassword();
        networkRouteSettings = networkRouteSettings.copyWith(
          proxyPasswordConfigured: secret?.isNotEmpty == true,
        );
      } catch (error, stackTrace) {
        // A failed lookup leaves the saved credential state unknown.
        AppLogService.warning(
          'settings_read_proxy_password_failed',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    await onNetworkRouteChanged?.call(networkRouteSettings, secret);
  }

  Future<void> _applyTranslationSettings({
    String? resolvedSecret,
    bool hasResolvedSecret = false,
  }) async {
    String? secret = hasResolvedSecret ? resolvedSecret : null;
    if (!hasResolvedSecret && translationSettings.apiKeyConfigured) {
      try {
        secret = await _readTranslationApiKey();
        translationSettings = translationSettings.copyWith(
          apiKeyConfigured: secret?.trim().isNotEmpty == true,
        );
      } catch (error, stackTrace) {
        AppLogService.warning(
          'settings_read_translation_api_key_failed',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    await onTranslationSettingsChanged?.call(translationSettings, secret);
  }

  Future<void> _setSecretBackedSettings({
    required bool shouldReadPrevious,
    required Future<String?> Function() readSecret,
    required Future<void> Function(String?) writeSecret,
    required String? newSecret,
    required bool clearSecret,
    required bool hadConfiguredSecret,
    required void Function(String? previousSecret) validateAndAssign,
    required String rollbackLogKey,
    required Future<void> Function(String? committedSecret) afterSave,
  }) {
    String? previousSecret;
    String? committedSecret;
    var secretChanged = false;
    final hasNewSecret = newSecret != null && newSecret.isNotEmpty;
    return _change(
      () async {
        previousSecret = shouldReadPrevious ? await readSecret() : null;
        validateAndAssign(previousSecret);
        if (hasNewSecret) {
          await writeSecret(newSecret);
          secretChanged = true;
          committedSecret = newSecret;
        } else if (clearSecret &&
            (previousSecret != null || hadConfiguredSecret)) {
          await writeSecret(null);
          secretChanged = true;
          committedSecret = null;
        } else {
          committedSecret = previousSecret;
        }
      },
      forceSave: true,
      onFailure: () async {
        if (!secretChanged) return;
        try {
          await writeSecret(previousSecret);
        } catch (error, stackTrace) {
          AppLogService.warning(
            rollbackLogKey,
            error: error,
            stackTrace: stackTrace,
          );
        }
      },
      afterSave: (_) => afterSave(committedSecret),
    );
  }

  Future<void> setTranslationSettings(
    TranslationServiceSettings value, {
    String? apiKey,
    bool clearApiKey = false,
  }) {
    final trimmedKey = apiKey?.trim();
    final hasNewKey = trimmedKey != null && trimmedKey.isNotEmpty;
    return _setSecretBackedSettings(
      shouldReadPrevious:
          value.apiKeyConfigured ||
          translationSettings.apiKeyConfigured ||
          hasNewKey ||
          clearApiKey,
      readSecret: _readTranslationApiKey,
      writeSecret: _writeTranslationApiKey,
      newSecret: trimmedKey,
      clearSecret: clearApiKey,
      hadConfiguredSecret: translationSettings.apiKeyConfigured,
      validateAndAssign: (previousKey) {
        final committed = value.copyWith(
          apiBaseUrl: value.apiBaseUrl.trim(),
          model: value.model.trim(),
          customPrompt: normalizeCustomTranslationPrompt(value.customPrompt),
          apiKeyConfigured:
              !clearApiKey &&
              (hasNewKey || previousKey?.trim().isNotEmpty == true),
        );
        committed.validate();
        translationSettings = committed;
      },
      rollbackLogKey: 'settings_rollback_translation_api_key_failed',
      afterSave: (secret) => _applyTranslationSettings(
        resolvedSecret: secret,
        hasResolvedSecret: true,
      ),
    );
  }

  Future<void> setSelectedAsrModelId(String modelId) {
    final normalized = SubtitleModelStore.resolveAsrModel(modelId).id;
    return _setValue(
      unchanged: () => selectedAsrModelId == normalized,
      update: () => selectedAsrModelId = normalized,
    );
  }

  Future<void> setNetworkRouteSettings(
    NetworkRouteSettings value, {
    String? password,
  }) {
    final hasNewPassword = password != null && password.isNotEmpty;
    final clearStoredPassword =
        !value.proxyAuthenticationEnabled && !hasNewPassword;
    return _setSecretBackedSettings(
      shouldReadPrevious:
          value.proxyPasswordConfigured ||
          networkRouteSettings.proxyPasswordConfigured ||
          hasNewPassword,
      readSecret: _readProxyPassword,
      writeSecret: _writeProxyPassword,
      newSecret: password,
      clearSecret: clearStoredPassword,
      hadConfiguredSecret: networkRouteSettings.proxyPasswordConfigured,
      validateAndAssign: (previousPassword) {
        final committed = value.copyWith(
          proxyHost:
              NetworkRouteSettings.normalizeHost(value.proxyHost) ??
              value.proxyHost.trim(),
          proxyUsername: value.proxyUsername.trim(),
          customDnsServer:
              NetworkRouteSettings.normalizeDns(value.customDnsServer) ??
              value.customDnsServer.trim(),
          proxyPasswordConfigured:
              !clearStoredPassword &&
              (hasNewPassword || previousPassword?.isNotEmpty == true),
        );
        committed.validate();
        if (committed.proxyMode == AppProxyMode.socks5 &&
            committed.proxyAuthenticationEnabled &&
            utf8.encode(hasNewPassword ? password : previousPassword!).length >
                255) {
          throw const FormatException(
            'SOCKS5 password exceeds 255 UTF-8 bytes',
          );
        }
        networkRouteSettings = committed;
      },
      rollbackLogKey: 'settings_rollback_proxy_password_failed',
      afterSave: (secret) => _applyNetworkRoute(
        resolvedSecret: secret,
        hasResolvedSecret: true,
      ),
    );
  }

  Future<void> setAsmrApiDomain(String domain) {
    if (!asmrApiDomains.contains(domain)) {
      throw ArgumentError.value(domain, 'domain');
    }
    return _setValue(
      unchanged: () => asmrApiDomain == domain,
      update: () => asmrApiDomain = domain,
    );
  }

  Future<void> setAsmrDownloadDestinationRoot(String? destinationRoot) =>
      _change(() async {
        asmrDownloadDestinationRoot = _optionalString(destinationRoot);
      });

  Future<void> setLibrarySortOptions({
    required LibrarySortCriterion criterion,
    required bool ascending,
    required bool groupByLibrary,
  }) => _setValue(
    unchanged: () =>
        librarySortCriterion == criterion &&
        librarySortAscending == ascending &&
        libraryGroupByLibrary == groupByLibrary,
    update: () {
      librarySortCriterion = criterion;
      librarySortAscending = ascending;
      libraryGroupByLibrary = groupByLibrary;
    },
  );

  Future<void> setPlaylistSortOptions({
    required PlaylistSortCriterion criterion,
    required bool ascending,
    required bool groupByLibrary,
  }) => _setValue(
    unchanged: () =>
        playlistSortCriterion == criterion &&
        playlistSortAscending == ascending &&
        playlistGroupByLibrary == groupByLibrary,
    update: () {
      playlistSortCriterion = criterion;
      playlistSortAscending = ascending;
      playlistGroupByLibrary = groupByLibrary;
    },
  );

  Future<void> toggleLibraryPathsPinned(Iterable<String> paths) {
    final normalized = paths.map(PathMatcher.normalize).toList(growable: false);
    return _change(() async {
      if (normalized.isEmpty) return;
      final allPinned = normalized.every(pinnedLibraryPaths.contains);
      pinnedLibraryPaths = allPinned
          ? pinnedLibraryPaths.where((p) => !normalized.contains(p)).toList()
          : <String>{...pinnedLibraryPaths, ...normalized}.toList();
    });
  }

  Future<void> toggleLibraryPathPinned(String path) =>
      toggleLibraryPathsPinned([path]);

  Future<void> retargetPinnedLibraryPaths(
    String oldPath,
    String newPath,
  ) => _change(() async {
    final seen = <String>{};
    final updated = [
      for (final pinned in pinnedLibraryPaths)
        PathMatcher.replaceWithinOrEqual(pinned, oldPath, newPath),
    ].where((value) => seen.add(PathMatcher.equivalenceKey(value))).toList();
    pinnedLibraryPaths = updated;
  });

  Future<void> recordSearchQuery(String query, {required bool online}) {
    final normalized = canonicalElementQuery(query);
    if (normalized.isEmpty) return Future<void>.value();
    return _change(() async {
      final history = online ? asmrSearchHistory : librarySearchHistory;
      final next = _decodeSearchHistory(<String>[normalized, ...history]);
      if (online) {
        asmrSearchHistory = next;
      } else {
        librarySearchHistory = next;
      }
    });
  }

  Future<bool> removeSearchHistoryEntry(
    String query, {
    required bool online,
  }) async {
    final normalized = canonicalElementQuery(query).toLowerCase();
    if (normalized.isEmpty) return false;
    var removed = false;
    await _change(() async {
      final history = online ? asmrSearchHistory : librarySearchHistory;
      final index = history.indexWhere(
        (entry) => entry.toLowerCase() == normalized,
      );
      if (index == -1) return;
      final next = List<String>.unmodifiable(history.toList()..removeAt(index));
      if (online) {
        asmrSearchHistory = next;
      } else {
        librarySearchHistory = next;
      }
      removed = true;
    });
    return removed;
  }

  Future<List<String>> clearSearchHistory({required bool online}) async {
    var removed = const <String>[];
    await _change(() async {
      removed = List<String>.unmodifiable(
        online ? asmrSearchHistory : librarySearchHistory,
      );
      if (online) {
        asmrSearchHistory = const <String>[];
      } else {
        librarySearchHistory = const <String>[];
      }
    });
    return removed;
  }

  Future<void> restoreSearchHistory(
    List<String> removed, {
    required bool online,
  }) => _change(() async {
    final history = online ? asmrSearchHistory : librarySearchHistory;
    final restored = _decodeSearchHistory(<String>[...history, ...removed]);
    if (online) {
      asmrSearchHistory = restored;
    } else {
      librarySearchHistory = restored;
    }
  });

  Future<void> unpinPlaylistSessions(Iterable<String> sessionIds) {
    final targets = sessionIds.toSet();
    return _change(() async {
      pinnedPlaylistSessionIds = pinnedPlaylistSessionIds
          .where((id) => !targets.contains(id))
          .toList();
    });
  }

  Future<void> togglePlaylistSessionsPinned(Iterable<String> sessionIds) {
    final ids = sessionIds.toList(growable: false);
    return _change(() async {
      if (ids.isEmpty) return;
      final pinnedSet = pinnedPlaylistSessionIds.toSet();
      final allPinned = ids.every(pinnedSet.contains);
      final idSet = ids.toSet();
      pinnedPlaylistSessionIds = allPinned
          ? pinnedPlaylistSessionIds
                .where((id) => !idSet.contains(id))
                .toList()
          : <String>{...pinnedPlaylistSessionIds, ...ids}.toList();
    });
  }

  Future<void> togglePlaylistSessionPinned(String sessionId) =>
      togglePlaylistSessionsPinned([sessionId]);
  Future<void> unpinPlaylistSession(String sessionId) =>
      unpinPlaylistSessions([sessionId]);

  Future<void> saveCustomEqPreset(EqPreset preset) => _change(() async {
    customEqPresets = <EqPreset>[...customEqPresets, preset];
  });

  Future<void> deleteCustomEqPreset(
    String id, {
    required Future<bool> Function() resetSessions,
  }) => _change(
    () async {
      customEqPresets = customEqPresets
          .where((preset) => preset.id != id)
          .toList();
    },
    afterSave: (previous) async {
      var reset = false;
      try {
        reset = await resetSessions();
      } finally {
        if (!reset) {
          final savedPresets = customEqPresets;
          customEqPresets = previous.customEqPresets;
          try {
            await persist();
          } catch (_) {
            customEqPresets = savedPresets;
            rethrow;
          }
        }
      }
    },
  );

  Future<void> setAutoCheckUpdates(bool enabled) => _setValue(
    unchanged: () => autoCheckUpdates == enabled,
    update: () => autoCheckUpdates = enabled,
  );

  Future<void> setDlsiteMetadataLanguage(ContentLanguagePreference language) =>
      _setValue(
        unchanged: () => dlsiteMetadataLanguage == language,
        update: () => dlsiteMetadataLanguage = language,
      );

  Future<void> setMaxCacheBytes(
    int bytes, {
    Future<void> Function()? afterSave,
  }) => _setValue(
    unchanged: () => maxCacheBytes == bytes,
    update: () => maxCacheBytes = bytes,
    afterSave: afterSave,
  );

  Future<void> setAsmrPlaybackCacheEnabled(bool enabled) => _setValue(
    unchanged: () => asmrPlaybackCacheEnabled == enabled,
    update: () => asmrPlaybackCacheEnabled = enabled,
  );

  Future<void> setPrivatePlayback(
    bool enabled, {
    Future<void> Function()? afterSave,
  }) => _setValue(
    unchanged: () => privatePlayback == enabled,
    update: () => privatePlayback = enabled,
    afterSave: afterSave,
    applyWhenUnchanged: true,
  );

  Future<void> setHeadphonesOnly(
    bool enabled, {
    Future<void> Function()? afterSave,
  }) => _setValue(
    unchanged: () => headphonesOnly == enabled,
    update: () => headphonesOnly = enabled,
    afterSave: afterSave,
    applyWhenUnchanged: true,
  );

  Future<void> setRecordPlaybackProgress(bool enabled) => _setValue(
    unchanged: () => recordPlaybackProgress == enabled,
    update: () => recordPlaybackProgress = enabled,
  );

  Future<void> setAllowVideoPlayback(bool enabled) => _setValue(
    unchanged: () => allowVideoPlayback == enabled,
    update: () => allowVideoPlayback = enabled,
  );

  Future<void> setHapticFeedbackEnabled(bool enabled) => _setValue(
    unchanged: () => hapticFeedbackEnabled == enabled,
    update: () {
      hapticFeedbackEnabled = enabled;
      AppInteractionFeedbackSettings.hapticFeedbackEnabled = enabled;
    },
  );

  Future<void> setShowLocalLibrary(bool enabled) => _change(() async {
    if (!enabled && !showAsmrOne) return;
    showLocalLibrary = enabled;
    if (!enabled && startupPage == StartupPage.library) {
      startupPage = StartupPage.asmrOne;
    }
  });

  Future<void> setShowAsmrOne(bool enabled) => _change(() async {
    if (!enabled && !showLocalLibrary) return;
    showAsmrOne = enabled;
    if (!enabled && startupPage == StartupPage.asmrOne) {
      startupPage = StartupPage.library;
    }
  });

  Future<void> setShowMyPage(bool enabled) => _change(() async {
    showMyPage = enabled;
    if (!enabled && startupPage == StartupPage.my) {
      startupPage = StartupPage.playlist;
    }
  });

  Future<void> setStartupPage(StartupPage page) => _change(() async {
    if (page != StartupPage.my || showMyPage) startupPage = page;
  });

  Future<void> setCoverImageResolution(
    CoverImageResolution resolution, {
    Future<void> Function()? afterSave,
  }) => _setValue(
    unchanged: () => coverImageResolution == resolution,
    update: () => coverImageResolution = resolution,
    afterSave: afterSave,
  );

  Future<void> setWorkNameDisplay(WorkNameDisplay mode) => _setValue(
    unchanged: () => workNameDisplay == mode,
    update: () => workNameDisplay = mode,
  );

  Future<void> setWorkLibraryDisplayMode(WorkLibraryDisplayMode mode) =>
      _setValue(
        unchanged: () => workLibraryDisplayMode == mode,
        update: () => workLibraryDisplayMode = mode,
      );

  Future<void> setListeningChartStyle(ListeningChartStyle style) => _setValue(
    unchanged: () => listeningChartStyle == style,
    update: () => listeningChartStyle = style,
  );

  Future<void> setAudioWaveformEnabled(bool enabled) => _setValue(
    unchanged: () => audioWaveformEnabled == enabled,
    update: () => audioWaveformEnabled = enabled,
  );

  Future<void> setPreferEmbeddedCover(
    bool enabled, {
    Future<void> Function()? afterSave,
  }) => _setValue(
    unchanged: () => preferEmbeddedCover == enabled,
    update: () => preferEmbeddedCover = enabled,
    afterSave: afterSave,
  );

  Future<void> setAsmrDownloadConflictPolicy(
    AsmrDownloadConflictPolicy policy,
  ) => _setValue(
    unchanged: () => asmrDownloadConflictPolicy == policy,
    update: () => asmrDownloadConflictPolicy = policy,
  );

  Future<void> setAsmrDownloadSaveMetadata(bool enabled) => _setValue(
    unchanged: () => asmrDownloadSaveMetadata == enabled,
    update: () => asmrDownloadSaveMetadata = enabled,
  );

  Future<void> setAsmrDownloadRetryCount(int count) {
    final normalized = normalizeAsmrDownloadRetryCount(count);
    return _setValue(
      unchanged: () => asmrDownloadRetryCount == normalized,
      update: () => asmrDownloadRetryCount = normalized,
    );
  }

  Future<void> setAsmrDownloadThreadCount(int count) {
    final normalized = normalizeAsmrDownloadThreadCount(count);
    return _setValue(
      unchanged: () => asmrDownloadThreadCount == normalized,
      update: () => asmrDownloadThreadCount = normalized,
    );
  }

  Future<void> setAsmrDownloadSaveCover(bool enabled) => _setValue(
    unchanged: () => asmrDownloadSaveCover == enabled,
    update: () => asmrDownloadSaveCover = enabled,
  );

  Future<void> setAsmrDownloadFolderNameFields(
    Iterable<AsmrDownloadFolderNameField> fields,
  ) {
    final normalized = normalizeAsmrDownloadFolderNameFields(fields);
    return _change(() async {
      asmrDownloadFolderNameFields = normalized;
    });
  }

  Future<void> setAudioDeviceDisconnectBehavior(
    AudioDeviceDisconnectBehavior behavior, {
    Future<void> Function()? afterSave,
  }) => _setValue(
    unchanged: () => audioDeviceDisconnectBehavior == behavior,
    update: () => audioDeviceDisconnectBehavior = behavior,
    afterSave: afterSave,
    applyWhenUnchanged: true,
  );

  Future<void> setAudioFocusStrategy(
    AudioFocusStrategy strategy, {
    Future<void> Function()? afterSave,
  }) => _setValue(
    unchanged: () => audioFocusStrategy == strategy,
    update: () => audioFocusStrategy = strategy,
    afterSave: afterSave,
    applyWhenUnchanged: true,
  );

  Future<void> setTransientAudioFocusLossBehavior(
    TransientAudioFocusLossBehavior behavior, {
    Future<void> Function()? afterSave,
  }) => _setValue(
    unchanged: () => transientAudioFocusLossBehavior == behavior,
    update: () => transientAudioFocusLossBehavior = behavior,
    afterSave: afterSave,
    applyWhenUnchanged: true,
  );

  Future<void> setInterruptionResumeBehavior(
    InterruptionResumeBehavior behavior, {
    Future<void> Function()? afterSave,
  }) => _setValue(
    unchanged: () => interruptionResumeBehavior == behavior,
    update: () => interruptionResumeBehavior = behavior,
    afterSave: afterSave,
    applyWhenUnchanged: true,
  );

  Future<void> setReduceAnimations(bool enabled) => _setValue(
    unchanged: () => reduceAnimations == enabled,
    update: () => reduceAnimations = enabled,
  );

  Future<void> setSleepModeAutoTrigger(SleepModeAutoTrigger trigger) =>
      _setValue(
        unchanged: () => sleepModeAutoTrigger == trigger,
        update: () => sleepModeAutoTrigger = trigger,
      );

  Future<void> _setValue({
    required bool Function() unchanged,
    required void Function() update,
    Future<void> Function()? afterSave,
    bool applyWhenUnchanged = false,
  }) => _change(
    () async {
      if (!unchanged()) update();
    },
    afterSave: afterSave == null ? null : (_) => afterSave(),
    applyWhenUnchanged: applyWhenUnchanged,
  );

  Future<void> _writeTail = Future<void>.value();
  final _pendingWrites = <Future<void>>{};
  int _activeQueueCount = 0;

  /// Waits for writes already submitted, preserving their failure results.
  Future<void> flushPendingWrites() => Future.wait(_pendingWrites.toList());

  Future<void> _enqueue(
    Future<void> Function() action, {
    bool trackPendingWrite = false,
  }) {
    _activeQueueCount++;
    final operation = _writeTail.then((_) => action());
    if (trackPendingWrite) _pendingWrites.add(operation);
    _writeTail = operation.then<void>(
      (_) {
        _activeQueueCount--;
        if (trackPendingWrite) _pendingWrites.remove(operation);
      },
      onError: (Object _, StackTrace _) {
        _activeQueueCount--;
        if (trackPendingWrite) _pendingWrites.remove(operation);
      },
    );
    return operation;
  }

  Future<void> _change(
    Future<void> Function() update, {
    Future<void> Function(SettingsState)? afterSave,
    Future<void> Function()? onFailure,
    bool forceSave = false,
    bool applyWhenUnchanged = false,
  }) => _enqueue(() async {
    final snapshot = _snapshot(isInitialized: slice.state.isInitialized);
    try {
      final bool needsSave;
      try {
        await update();
        needsSave =
            forceSave ||
            _snapshot(isInitialized: snapshot.isInitialized) != snapshot;
        if (needsSave) await persist();
      } catch (_) {
        _restore(snapshot);
        await onFailure?.call();
        rethrow;
      }
      // Side effects run after the commit while the queue is still held.
      // Their failure must not undo only the in-memory copy of saved settings.
      if (needsSave || applyWhenUnchanged) await afterSave?.call(snapshot);
    } finally {
      syncSlice(isInitialized: snapshot.isInitialized);
    }
  }, trackPendingWrite: true);

  void _restore(SettingsState snapshot) {
    networkRouteSettings = snapshot.networkRouteSettings;
    translationSettings = snapshot.translationSettings;
    selectedAsrModelId = snapshot.selectedAsrModelId;
    asmrApiDomain = snapshot.asmrApiDomain;
    autoCheckUpdates = snapshot.autoCheckUpdates;
    dlsiteMetadataLanguage = snapshot.dlsiteMetadataLanguage;
    librarySortCriterion = snapshot.librarySortCriterion;
    librarySortAscending = snapshot.librarySortAscending;
    libraryGroupByLibrary = snapshot.libraryGroupByLibrary;
    pinnedLibraryPaths = snapshot.pinnedLibraryPaths;
    librarySearchHistory = snapshot.librarySearchHistory;
    asmrSearchHistory = snapshot.asmrSearchHistory;
    playlistSortCriterion = snapshot.playlistSortCriterion;
    playlistSortAscending = snapshot.playlistSortAscending;
    playlistGroupByLibrary = snapshot.playlistGroupByLibrary;
    pinnedPlaylistSessionIds = snapshot.pinnedPlaylistSessionIds;
    customEqPresets = snapshot.customEqPresets;
    maxCacheBytes = snapshot.maxCacheBytes;
    asmrPlaybackCacheEnabled = snapshot.asmrPlaybackCacheEnabled;
    recordPlaybackProgress = snapshot.recordPlaybackProgress;
    privatePlayback = snapshot.privatePlayback;
    headphonesOnly = snapshot.headphonesOnly;
    allowVideoPlayback = snapshot.allowVideoPlayback;
    hapticFeedbackEnabled = snapshot.hapticFeedbackEnabled;
    showLocalLibrary = snapshot.showLocalLibrary;
    showAsmrOne = snapshot.showAsmrOne;
    showMyPage = snapshot.showMyPage;
    workNameDisplay = snapshot.workNameDisplay;
    workLibraryDisplayMode = snapshot.workLibraryDisplayMode;
    listeningChartStyle = snapshot.listeningChartStyle;
    startupPage = snapshot.startupPage;
    coverImageResolution = snapshot.coverImageResolution;
    preferEmbeddedCover = snapshot.preferEmbeddedCover;
    audioWaveformEnabled = snapshot.audioWaveformEnabled;
    asmrDownloadDestinationRoot = snapshot.asmrDownloadDestinationRoot;
    asmrDownloadConflictPolicy = snapshot.asmrDownloadConflictPolicy;
    asmrDownloadRetryCount = snapshot.asmrDownloadRetryCount;
    asmrDownloadThreadCount = snapshot.asmrDownloadThreadCount;
    asmrDownloadSaveMetadata = snapshot.asmrDownloadSaveMetadata;
    asmrDownloadSaveCover = snapshot.asmrDownloadSaveCover;
    asmrDownloadFolderNameFields = snapshot.asmrDownloadFolderNameFields;
    audioDeviceDisconnectBehavior = snapshot.audioDeviceDisconnectBehavior;
    audioFocusStrategy = snapshot.audioFocusStrategy;
    transientAudioFocusLossBehavior = snapshot.transientAudioFocusLossBehavior;
    interruptionResumeBehavior = snapshot.interruptionResumeBehavior;
    sleepModeAutoTrigger = snapshot.sleepModeAutoTrigger;
    reduceAnimations = snapshot.reduceAnimations;
    AppInteractionFeedbackSettings.hapticFeedbackEnabled =
        hapticFeedbackEnabled;
  }

  void _resetValues() => _restore(SettingsState());

  String? _optionalString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  List<EqPreset> _decodeEqPresets(Object? value) {
    if (value is! List) return const <EqPreset>[];
    return value
        .map(EqPreset.fromJson)
        .where((preset) => preset.id.isNotEmpty && preset.labelKey.isNotEmpty)
        .toList(growable: false);
  }

  List<String> _decodeSearchHistory(Object? value, {bool legacy = false}) {
    if (value is! List) return const <String>[];
    final seen = <String>{};
    return List<String>.unmodifiable(
      value
          .whereType<String>()
          .map(legacy ? legacySearchElements : canonicalElementQuery)
          .where((query) {
            return query.isNotEmpty && seen.add(query.toLowerCase());
          })
          .take(50),
    );
  }

  void syncSlice({bool isInitialized = false}) {
    slice.update(_snapshot(isInitialized: isInitialized));
  }

  SettingsState _snapshot({required bool isInitialized}) {
    final previous = slice.state;
    return SettingsState(
      networkRouteSettings: networkRouteSettings,
      translationSettings: translationSettings,
      selectedAsrModelId: selectedAsrModelId,
      asmrApiDomain: asmrApiDomain,
      autoCheckUpdates: autoCheckUpdates,
      dlsiteMetadataLanguage: dlsiteMetadataLanguage,
      librarySortCriterion: librarySortCriterion,
      librarySortAscending: librarySortAscending,
      libraryGroupByLibrary: libraryGroupByLibrary,
      pinnedLibraryPaths:
          listEquals(previous.pinnedLibraryPaths, pinnedLibraryPaths)
          ? previous.pinnedLibraryPaths
          : pinnedLibraryPaths,
      librarySearchHistory:
          listEquals(previous.librarySearchHistory, librarySearchHistory)
          ? previous.librarySearchHistory
          : librarySearchHistory,
      asmrSearchHistory:
          listEquals(previous.asmrSearchHistory, asmrSearchHistory)
          ? previous.asmrSearchHistory
          : asmrSearchHistory,
      playlistSortCriterion: playlistSortCriterion,
      playlistSortAscending: playlistSortAscending,
      playlistGroupByLibrary: playlistGroupByLibrary,
      pinnedPlaylistSessionIds:
          listEquals(
            previous.pinnedPlaylistSessionIds,
            pinnedPlaylistSessionIds,
          )
          ? previous.pinnedPlaylistSessionIds
          : pinnedPlaylistSessionIds,
      customEqPresets: listEquals(previous.customEqPresets, customEqPresets)
          ? previous.customEqPresets
          : List<EqPreset>.unmodifiable(customEqPresets),
      maxCacheBytes: maxCacheBytes,
      asmrPlaybackCacheEnabled: asmrPlaybackCacheEnabled,
      recordPlaybackProgress: recordPlaybackProgress,
      privatePlayback: privatePlayback,
      headphonesOnly: headphonesOnly,
      allowVideoPlayback: allowVideoPlayback,
      hapticFeedbackEnabled: hapticFeedbackEnabled,
      showLocalLibrary: showLocalLibrary,
      showAsmrOne: showAsmrOne,
      showMyPage: showMyPage,
      workNameDisplay: workNameDisplay,
      workLibraryDisplayMode: workLibraryDisplayMode,
      listeningChartStyle: listeningChartStyle,
      startupPage: startupPage,
      coverImageResolution: coverImageResolution,
      preferEmbeddedCover: preferEmbeddedCover,
      audioWaveformEnabled: audioWaveformEnabled,
      asmrDownloadDestinationRoot: asmrDownloadDestinationRoot,
      asmrDownloadConflictPolicy: asmrDownloadConflictPolicy,
      asmrDownloadRetryCount: asmrDownloadRetryCount,
      asmrDownloadThreadCount: asmrDownloadThreadCount,
      asmrDownloadSaveMetadata: asmrDownloadSaveMetadata,
      asmrDownloadSaveCover: asmrDownloadSaveCover,
      asmrDownloadFolderNameFields:
          listEquals(
            previous.asmrDownloadFolderNameFields,
            asmrDownloadFolderNameFields,
          )
          ? previous.asmrDownloadFolderNameFields
          : List<AsmrDownloadFolderNameField>.unmodifiable(
              asmrDownloadFolderNameFields,
            ),
      audioDeviceDisconnectBehavior: audioDeviceDisconnectBehavior,
      audioFocusStrategy: audioFocusStrategy,
      transientAudioFocusLossBehavior: transientAudioFocusLossBehavior,
      interruptionResumeBehavior: interruptionResumeBehavior,
      reduceAnimations: reduceAnimations,
      sleepModeAutoTrigger: sleepModeAutoTrigger,
      isInitialized: isInitialized,
    );
  }

  Future<void> dispose() async {
    await _writeTail;
    await slice.dispose();
  }
}
