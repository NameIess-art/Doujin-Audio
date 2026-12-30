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
    this.onWindowsLaunchAtStartupChanged,
    this.onNetworkRouteChanged,
    this.onTranslationSettingsChanged,
    Future<String?> Function()? readProxyPassword,
    Future<void> Function(String?)? writeProxyPassword,
    Future<String?> Function()? readTranslationApiKey,
    Future<void> Function(String?)? writeTranslationApiKey,
  }) : _readProxyPassword =
           readProxyPassword ?? (() => _storage.read(key: proxyPasswordKey)),
       _writeProxyPassword =
           writeProxyPassword ??
           ((value) => _writeSecret(proxyPasswordKey, value)),
       _readTranslationApiKey =
           readTranslationApiKey ??
           (() => _storage.read(key: translationApiKey)),
       _writeTranslationApiKey =
           writeTranslationApiKey ??
           ((value) => _writeSecret(translationApiKey, value));

  static const proxyPasswordKey = 'network_proxy_password_v1';
  static const translationApiKey = 'translation_llm_api_key_v1';
  static const _storage = FlutterSecureStorage();

  static Future<void> _writeSecret(String key, String? value) => value == null
      ? _storage.delete(key: key)
      : _storage.write(key: key, value: value);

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

  static Map<String, String> windowsDiagnosticSettings() {
    final saved = AppPreferences.readJsonSync<Map<String, dynamic>>(
      _playbackSettingsKey, _decodePlayback,
    );
    final route = saved?['networkRouteSettings'];
    final mode = route is Map ? route['proxyMode'] : null;
    return {
      'networkRouteMode': AppProxyMode.values.firstWhere(
        (value) => value.name == mode,
        orElse: () => AppProxyMode.system,
      ).name,
      'closeBehavior': WindowsCloseBehavior.values.firstWhere(
        (value) => value.name == saved?['windowsCloseBehavior'],
        orElse: () => WindowsCloseBehavior.minimizeToTray,
      ).name,
    };
  }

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
  final Future<void> Function(bool)? onWindowsLaunchAtStartupChanged;
  WindowsCloseBehavior windowsCloseBehavior = WindowsCloseBehavior.minimizeToTray;
  bool windowsLaunchAtStartup = false;
  String? windowsAudioOutputDeviceId;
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
  int asmrDownloadSpeedLimitMB = 0;
  String asmrDownloadGroups = 'all';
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
  int timerFadeOutDurationSeconds = 30;
  bool softTransitionFadeEnabled = false;
  bool resumeOnHeadphoneReconnect = false;
  bool rememberWorkEffectsEnabled = false;
  bool reduceAnimations = false;
  final AudioStateSlice<SettingsState> slice = AudioStateSlice<SettingsState>(
    SettingsState(),
  );

  static Map<String, dynamic> _decodePlayback(Object? value) =>
      (value as Map<Object?, Object?>).map(
        (key, value) => MapEntry(key.toString(), value),
      );

  bool loadPersistedPresentationStateSync() {
    if (!AppPreferences.isInitialized || _activeQueueCount > 0) return false;
    _resetValues();
    final playback = AppPreferences.readJsonSync<Map<String, dynamic>>(
      _playbackSettingsKey,
      _decodePlayback,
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
      _decodePlayback,
    );
    _applyPlaybackSettings(playback);
    await _applyRuntimeSettings(enforceCacheLimit: enforceCacheLimit);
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
    if (playback == null) return;
    bool readBool(String key, bool fallback) {
      final value = playback[key];
      return value is bool ? value : fallback;
    }

    String? readString(String key) {
      final value = playback[key];
      return value is String ? value : null;
    }

    int? readInt(String key) {
      final value = playback[key];
      return value is num && value.isFinite ? value.toInt() : null;
    }

    T readEnum<T extends Enum>(String key, List<T> values, T fallback) =>
        values.firstWhere(
          (value) => value.name == playback[key],
          orElse: () => fallback,
        );
    List<String> readStrings(String key) {
      final items = playback[key];
      return items is List
          ? items.map((item) => item.toString()).toList()
          : <String>[];
    }

    networkRouteSettings = NetworkRouteSettings.fromJson(
      playback['networkRouteSettings'],
    );
    translationSettings = TranslationServiceSettings.fromJson(
      playback['translationSettings'],
    );
    selectedAsrModelId = SubtitleModelStore.resolveAsrModel(
      readString('selectedAsrModelId'),
    ).id;
    final storedDomain = readString('asmrApiDomain');
    if (storedDomain != null && asmrApiDomains.contains(storedDomain)) {
      asmrApiDomain = storedDomain;
    }
    startupPage = readEnum('startupPage', StartupPage.values, startupPage);
    // Older builds used "my" for the combined tab and stored its active page.
    if (startupPage == StartupPage.my &&
        playback['mySettingsPageMode'] == 'settings') {
      startupPage = StartupPage.settings;
    }
    autoCheckUpdates = readBool('autoCheckUpdates', false);
    if (defaultTargetPlatform == TargetPlatform.windows) {
      windowsCloseBehavior = readEnum('windowsCloseBehavior',
          WindowsCloseBehavior.values, WindowsCloseBehavior.minimizeToTray);
      windowsLaunchAtStartup = readBool('windowsLaunchAtStartup', false);
      windowsAudioOutputDeviceId = _optionalString(
        playback['windowsAudioOutputDeviceId'],
      );
    }
    privatePlayback = readBool('privatePlayback', false);
    headphonesOnly = readBool('headphonesOnly', false);
    recordPlaybackProgress = readBool('recordPlaybackProgress', true);
    allowVideoPlayback = readBool('allowVideoPlayback', true);
    asmrPlaybackCacheEnabled = readBool('asmrPlaybackCacheEnabled', true);
    hapticFeedbackEnabled = readBool('hapticFeedbackEnabled', true);
    AppInteractionFeedbackSettings.hapticFeedbackEnabled =
        hapticFeedbackEnabled;
    showLocalLibrary = readBool('showLocalLibrary', true);
    showAsmrOne = readBool('showAsmrOne', true);
    showMyPage = readBool('showMyPage', true);
    if (!showMyPage && startupPage == StartupPage.my) {
      startupPage = StartupPage.playlist;
    }
    workNameDisplay = readEnum(
      'workNameDisplay',
      WorkNameDisplay.values,
      workNameDisplay,
    );
    workLibraryDisplayMode = readEnum(
      'workLibraryDisplayMode',
      WorkLibraryDisplayMode.values,
      workLibraryDisplayMode,
    );
    listeningChartStyle = readEnum(
      'listeningChartStyle',
      ListeningChartStyle.values,
      listeningChartStyle,
    );
    if (!showLocalLibrary && !showAsmrOne) {
      showLocalLibrary = true;
    }
    coverImageResolution = readEnum(
      'coverImageResolution',
      CoverImageResolution.values,
      coverImageResolution,
    );
    audioWaveformEnabled = readBool('audioWaveformEnabled', false);
    // Older builds stored this preference under the audio-only key.
    preferEmbeddedCover = readBool(
      'preferEmbeddedCover',
      readBool('preferEmbeddedAudioCover', false),
    );
    asmrDownloadDestinationRoot = _optionalString(
      playback['asmrDownloadDestinationRoot'],
    );
    asmrDownloadConflictPolicy = readEnum(
      'asmrDownloadConflictPolicy',
      AsmrDownloadConflictPolicy.values,
      asmrDownloadConflictPolicy,
    );
    asmrDownloadSaveMetadata = readBool('asmrDownloadSaveMetadata', true);
    final speed = readInt('asmrDownloadSpeedLimitMB');
    asmrDownloadSpeedLimitMB = asmrDownloadSpeedLimits.contains(speed)
        ? speed!
        : 0;
    asmrDownloadGroups = normalizeDownloadGroups(
      readString('asmrDownloadGroups'),
    );
    asmrDownloadSaveCover = readBool('asmrDownloadSaveCover', true);
    asmrDownloadRetryCount = normalizeAsmrDownloadRetryCount(
      readInt('asmrDownloadRetryCount') ?? kDefaultAsmrDownloadRetryCount,
    );
    asmrDownloadThreadCount = normalizeAsmrDownloadThreadCount(
      readInt('asmrDownloadThreadCount') ?? kDefaultAsmrDownloadThreadCount,
    );
    asmrDownloadFolderNameFields = decodeAsmrDownloadFolderNameFields(
      playback['asmrDownloadFolderNameFields'],
    );
    audioDeviceDisconnectBehavior = readEnum(
      'audioDeviceDisconnectBehavior',
      AudioDeviceDisconnectBehavior.values,
      audioDeviceDisconnectBehavior,
    );
    audioFocusStrategy = readEnum(
      'audioFocusStrategy',
      AudioFocusStrategy.values,
      audioFocusStrategy,
    );
    transientAudioFocusLossBehavior = readEnum(
      'transientAudioFocusLossBehavior',
      TransientAudioFocusLossBehavior.values,
      transientAudioFocusLossBehavior,
    );
    interruptionResumeBehavior = readEnum(
      'interruptionResumeBehavior',
      InterruptionResumeBehavior.values,
      interruptionResumeBehavior,
    );
    sleepModeAutoTrigger = readEnum(
      'sleepModeAutoTrigger',
      SleepModeAutoTrigger.values,
      sleepModeAutoTrigger,
    );
    timerFadeOutDurationSeconds =
        (readInt('timerFadeOutDurationSeconds') ?? 30).clamp(10, 600);
    softTransitionFadeEnabled = readBool('softTransitionFadeEnabled', false);
    resumeOnHeadphoneReconnect = readBool('resumeOnHeadphoneReconnect', false);
    rememberWorkEffectsEnabled = readBool('rememberWorkEffectsEnabled', false);
    reduceAnimations = readBool('reduceAnimations', false);
    dlsiteMetadataLanguage = ContentLanguagePreference.fromName(
      playback['dlsiteMetadataLanguage'],
    );
    librarySortCriterion = readEnum(
      'librarySortCriterion',
      LibrarySortCriterion.values,
      librarySortCriterion,
    );
    librarySortAscending = readBool('librarySortAscending', true);
    libraryGroupByLibrary = readBool('libraryGroupByLibrary', false);
    playlistSortCriterion = readEnum(
      'playlistSortCriterion',
      PlaylistSortCriterion.values,
      playlistSortCriterion,
    );
    playlistSortAscending = readBool('playlistSortAscending', true);
    playlistGroupByLibrary = readBool('playlistGroupByLibrary', false);
    pinnedLibraryPaths = readStrings('pinnedLibraryPaths');
    pinnedPlaylistSessionIds = readStrings('pinnedPlaylistSessionIds');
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
        readInt('maxCacheBytes') ?? AppCacheService.defaultMaxCacheBytes;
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
        if (defaultTargetPlatform == TargetPlatform.windows) ...{
          'windowsCloseBehavior': windowsCloseBehavior.name,
          'windowsLaunchAtStartup': windowsLaunchAtStartup,
          'windowsAudioOutputDeviceId': windowsAudioOutputDeviceId,
        },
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
        'asmrDownloadSpeedLimitMB': asmrDownloadSpeedLimitMB,
        'asmrDownloadGroups': asmrDownloadGroups,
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
        'timerFadeOutDurationSeconds': timerFadeOutDurationSeconds,
        'softTransitionFadeEnabled': softTransitionFadeEnabled,
        'resumeOnHeadphoneReconnect': resumeOnHeadphoneReconnect,
        'rememberWorkEffectsEnabled': rememberWorkEffectsEnabled,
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
    required ({
      bool shouldReadPrevious,
      String? newSecret,
      bool clearSecret,
      bool hadConfiguredSecret,
      void Function(String? previousSecret) validateAndAssign,
    })
    Function()
    prepare,
    required Future<String?> Function() readSecret,
    required Future<void> Function(String?) writeSecret,
    required String rollbackLogKey,
    required Future<void> Function(String? committedSecret) afterSave,
  }) {
    String? previousSecret;
    String? committedSecret;
    var secretChanged = false;
    return _change(
      () async {
        final plan = prepare();
        final hasNewSecret =
            plan.newSecret != null && plan.newSecret!.isNotEmpty;
        previousSecret = plan.shouldReadPrevious ? await readSecret() : null;
        plan.validateAndAssign(previousSecret);
        if (hasNewSecret) {
          await writeSecret(plan.newSecret);
          secretChanged = true;
          committedSecret = plan.newSecret;
        } else if (plan.clearSecret &&
            (previousSecret != null || plan.hadConfiguredSecret)) {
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

  static String _normalizedTranslationEndpoint(String rawUrl) =>
      TranslationServiceSettings.resolveChatCompletionsUri(
        rawUrl,
      )?.toString() ??
      rawUrl.trim();

  Future<void> setTranslationSettings(
    TranslationServiceSettings value, {
    String? apiKey,
    bool clearApiKey = false,
  }) {
    final trimmedKey = apiKey?.trim();
    final hasNewKey = trimmedKey != null && trimmedKey.isNotEmpty;
    return _setSecretBackedSettings(
      prepare: () {
        // Compute endpoint identity inside the serialized write queue against
        // the latest committed state so queued updates cannot carry a key
        // across endpoints.
        final endpointChanged =
            _normalizedTranslationEndpoint(value.apiBaseUrl) !=
            _normalizedTranslationEndpoint(translationSettings.apiBaseUrl);
        final effectiveClearApiKey =
            clearApiKey || (endpointChanged && !hasNewKey);
        return (
          shouldReadPrevious:
              value.apiKeyConfigured ||
              translationSettings.apiKeyConfigured ||
              hasNewKey ||
              clearApiKey,
          newSecret: trimmedKey,
          clearSecret: effectiveClearApiKey,
          hadConfiguredSecret: translationSettings.apiKeyConfigured,
          validateAndAssign: (previousKey) {
            final committed = value.copyWith(
              apiBaseUrl: value.apiBaseUrl.trim(),
              model: value.model.trim(),
              customPrompt: normalizeCustomTranslationPrompt(
                value.customPrompt,
              ),
              apiKeyConfigured:
                  !effectiveClearApiKey &&
                  (hasNewKey || previousKey?.trim().isNotEmpty == true),
            );
            committed.validate();
            translationSettings = committed;
          },
        );
      },
      readSecret: _readTranslationApiKey,
      writeSecret: _writeTranslationApiKey,
      rollbackLogKey: 'settings_rollback_translation_api_key_failed',
      afterSave: (secret) => _applyTranslationSettings(
        resolvedSecret: secret,
        hasResolvedSecret: true,
      ),
    );
  }

  Future<void> setSelectedAsrModelId(String modelId) {
    final normalized = SubtitleModelStore.resolveAsrModel(modelId).id;
    return _setValue(() => selectedAsrModelId = normalized);
  }

  Future<void> setNetworkRouteSettings(
    NetworkRouteSettings value, {
    String? password,
  }) {
    final normalizedHost =
        NetworkRouteSettings.normalizeHost(value.proxyHost) ??
        value.proxyHost.trim();
    final normalizedUsername = value.proxyUsername.trim();
    final hasNewPassword = password != null && password.isNotEmpty;
    return _setSecretBackedSettings(
      prepare: () {
        // Compute proxy identity inside the serialized write queue against the
        // latest committed route so queued updates cannot carry a password
        // across proxy targets or accounts.
        final proxyIdentityChanged =
            value.proxyMode != networkRouteSettings.proxyMode ||
            normalizedHost != networkRouteSettings.proxyHost ||
            value.proxyPort != networkRouteSettings.proxyPort ||
            normalizedUsername != networkRouteSettings.proxyUsername;
        final clearStoredPassword =
            (!value.proxyAuthenticationEnabled && !hasNewPassword) ||
            (proxyIdentityChanged && !hasNewPassword);
        return (
          shouldReadPrevious:
              value.proxyPasswordConfigured ||
              networkRouteSettings.proxyPasswordConfigured ||
              hasNewPassword,
          newSecret: password,
          clearSecret: clearStoredPassword,
          hadConfiguredSecret: networkRouteSettings.proxyPasswordConfigured,
          validateAndAssign: (previousPassword) {
            final committed = value.copyWith(
              proxyHost: normalizedHost,
              proxyUsername: normalizedUsername,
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
                utf8
                        .encode(hasNewPassword ? password : previousPassword!)
                        .length >
                    255) {
              throw const FormatException(
                'SOCKS5 password exceeds 255 UTF-8 bytes',
              );
            }
            networkRouteSettings = committed;
          },
        );
      },
      readSecret: _readProxyPassword,
      writeSecret: _writeProxyPassword,
      rollbackLogKey: 'settings_rollback_proxy_password_failed',
      afterSave: (secret) =>
          _applyNetworkRoute(resolvedSecret: secret, hasResolvedSecret: true),
    );
  }

  Future<void> setAsmrApiDomain(String domain) {
    if (!asmrApiDomains.contains(domain)) {
      throw ArgumentError.value(domain, 'domain');
    }
    return _setValue(() => asmrApiDomain = domain);
  }

  Future<void> setAsmrDownloadDestinationRoot(String? destinationRoot) =>
      _change(() async {
        asmrDownloadDestinationRoot = _optionalString(destinationRoot);
      });

  Future<void> setLibrarySortOptions({
    required LibrarySortCriterion criterion,
    required bool ascending,
    required bool groupByLibrary,
  }) => _setValue(() {
    librarySortCriterion = criterion;
    librarySortAscending = ascending;
    libraryGroupByLibrary = groupByLibrary;
  });

  Future<void> setPlaylistSortOptions({
    required PlaylistSortCriterion criterion,
    required bool ascending,
    required bool groupByLibrary,
  }) => _setValue(() {
    playlistSortCriterion = criterion;
    playlistSortAscending = ascending;
    playlistGroupByLibrary = groupByLibrary;
  });

  List<String> _togglePinned(List<String> pinned, Set<String> targets) {
    if (targets.isEmpty) return pinned;
    return pinned.toSet().containsAll(targets)
        ? pinned.where((value) => !targets.contains(value)).toList()
        : <String>{...pinned, ...targets}.toList();
  }

  Future<void> toggleLibraryPathsPinned(Iterable<String> paths) {
    final targets = paths.map(PathMatcher.normalize).toSet();
    return _setValue(
      () => pinnedLibraryPaths = _togglePinned(pinnedLibraryPaths, targets),
    );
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

  Future<void> _updateHistory(
    bool online,
    List<String> Function(List<String>) update,
  ) => _setValue(() {
    if (online) {
      asmrSearchHistory = update(asmrSearchHistory);
    } else {
      librarySearchHistory = update(librarySearchHistory);
    }
  });

  Future<void> recordSearchQuery(String query, {required bool online}) {
    final normalized = canonicalElementQuery(query);
    if (normalized.isEmpty) return Future<void>.value();
    return _updateHistory(
      online,
      (history) => _decodeSearchHistory([normalized, ...history]),
    );
  }

  Future<bool> removeSearchHistoryEntry(
    String query, {
    required bool online,
  }) async {
    final normalized = canonicalElementQuery(query).toLowerCase();
    if (normalized.isEmpty) return false;
    var removed = false;
    await _updateHistory(online, (history) {
      final index = history.indexWhere(
        (entry) => entry.toLowerCase() == normalized,
      );
      if (index == -1) return history;
      removed = true;
      return List<String>.unmodifiable(history.toList()..removeAt(index));
    });
    return removed;
  }

  Future<List<String>> clearSearchHistory({required bool online}) async {
    late final List<String> removed;
    await _updateHistory(online, (history) {
      removed = List<String>.unmodifiable(history);
      return const <String>[];
    });
    return removed;
  }

  Future<void> restoreSearchHistory(
    List<String> removed, {
    required bool online,
  }) => _updateHistory(
    online,
    (history) => _decodeSearchHistory([...history, ...removed]),
  );

  Future<void> unpinPlaylistSessions(Iterable<String> sessionIds) {
    final targets = sessionIds.toSet();
    return _change(() async {
      pinnedPlaylistSessionIds = pinnedPlaylistSessionIds
          .where((id) => !targets.contains(id))
          .toList();
    });
  }

  Future<void> togglePlaylistSessionsPinned(Iterable<String> sessionIds) {
    final targets = sessionIds.toSet();
    return _setValue(
      () => pinnedPlaylistSessionIds = _togglePinned(
        pinnedPlaylistSessionIds,
        targets,
      ),
    );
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

  Future<void> setAutoCheckUpdates(bool enabled) =>
      _setValue(() => autoCheckUpdates = enabled);

  Future<void> setDlsiteMetadataLanguage(ContentLanguagePreference language) =>
      _setValue(() => dlsiteMetadataLanguage = language);

  Future<void> setMaxCacheBytes(
    int bytes, {
    Future<void> Function()? afterSave,
  }) => _setValue(() => maxCacheBytes = bytes, afterSave: afterSave);

  Future<void> setAsmrPlaybackCacheEnabled(bool enabled) =>
      _setValue(() => asmrPlaybackCacheEnabled = enabled);

  Future<void> setWindowsCloseBehavior(WindowsCloseBehavior value) =>
      _setValue(() => windowsCloseBehavior = value);

  Future<void> reconcileWindowsLaunchAtStartup(bool enabled) =>
      _setValue(() => windowsLaunchAtStartup = enabled);

  Future<void> setWindowsLaunchAtStartup(bool enabled) {
    final apply = onWindowsLaunchAtStartupChanged;
    if (apply == null) throw UnsupportedError('Windows startup unavailable');
    bool? previous;
    return _change(() async {
      if (enabled == windowsLaunchAtStartup) return;
      await apply(enabled);
      previous = windowsLaunchAtStartup;
      windowsLaunchAtStartup = enabled;
    }, onFailure: () async {
      if (previous != null) await apply(previous!);
    });
  }

  Future<void> setPrivatePlayback(
    bool enabled, {
    Future<void> Function()? afterSave,
  }) => _setValue(
    () => privatePlayback = enabled,
    afterSave: afterSave,
    applyWhenUnchanged: true,
  );

  Future<void> setHeadphonesOnly(
    bool enabled, {
    Future<void> Function()? afterSave,
  }) => _setValue(
    () => headphonesOnly = enabled,
    afterSave: afterSave,
    applyWhenUnchanged: true,
  );

  Future<void> setRecordPlaybackProgress(bool enabled) =>
      _setValue(() => recordPlaybackProgress = enabled);

  Future<void> setAllowVideoPlayback(bool enabled) =>
      _setValue(() => allowVideoPlayback = enabled);

  Future<void> setHapticFeedbackEnabled(bool enabled) => _setValue(() {
    if (hapticFeedbackEnabled == enabled) return;
    hapticFeedbackEnabled = enabled;
    AppInteractionFeedbackSettings.hapticFeedbackEnabled = enabled;
  });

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
  }) =>
      _setValue(() => coverImageResolution = resolution, afterSave: afterSave);

  Future<void> setWorkNameDisplay(WorkNameDisplay mode) =>
      _setValue(() => workNameDisplay = mode);

  Future<void> setWorkLibraryDisplayMode(WorkLibraryDisplayMode mode) =>
      _setValue(() => workLibraryDisplayMode = mode);

  Future<void> setListeningChartStyle(ListeningChartStyle style) =>
      _setValue(() => listeningChartStyle = style);

  Future<void> setAudioWaveformEnabled(bool enabled) =>
      _setValue(() => audioWaveformEnabled = enabled);

  Future<void> setPreferEmbeddedCover(
    bool enabled, {
    Future<void> Function()? afterSave,
  }) => _setValue(() => preferEmbeddedCover = enabled, afterSave: afterSave);

  Future<void> setAsmrDownloadConflictPolicy(
    AsmrDownloadConflictPolicy policy,
  ) => _setValue(() => asmrDownloadConflictPolicy = policy);

  Future<void> setAsmrDownloadSaveMetadata(bool enabled) =>
      _setValue(() => asmrDownloadSaveMetadata = enabled);

  Future<void> setAsmrDownloadRetryCount(int count) {
    final normalized = normalizeAsmrDownloadRetryCount(count);
    return _setValue(() => asmrDownloadRetryCount = normalized);
  }

  Future<void> setAsmrDownloadSpeedLimitMB(int value) => _setValue(
    () => asmrDownloadSpeedLimitMB = asmrDownloadSpeedLimits.contains(value)
        ? value
        : 0,
  );

  Future<void> setAsmrDownloadGroups(String groups) =>
      _setValue(() => asmrDownloadGroups = normalizeDownloadGroups(groups));

  Future<void> setAsmrDownloadThreadCount(int count) {
    final normalized = normalizeAsmrDownloadThreadCount(count);
    return _setValue(() => asmrDownloadThreadCount = normalized);
  }

  Future<void> setAsmrDownloadSaveCover(bool enabled) =>
      _setValue(() => asmrDownloadSaveCover = enabled);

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
    () => audioDeviceDisconnectBehavior = behavior,
    afterSave: afterSave,
    applyWhenUnchanged: true,
  );

  Future<void> setAudioFocusStrategy(
    AudioFocusStrategy strategy, {
    Future<void> Function()? afterSave,
  }) => _setValue(
    () => audioFocusStrategy = strategy,
    afterSave: afterSave,
    applyWhenUnchanged: true,
  );

  Future<void> setTransientAudioFocusLossBehavior(
    TransientAudioFocusLossBehavior behavior, {
    Future<void> Function()? afterSave,
  }) => _setValue(
    () => transientAudioFocusLossBehavior = behavior,
    afterSave: afterSave,
    applyWhenUnchanged: true,
  );

  Future<void> setInterruptionResumeBehavior(
    InterruptionResumeBehavior behavior, {
    Future<void> Function()? afterSave,
  }) => _setValue(
    () => interruptionResumeBehavior = behavior,
    afterSave: afterSave,
    applyWhenUnchanged: true,
  );

  Future<void> setReduceAnimations(bool enabled) =>
      _setValue(() => reduceAnimations = enabled);

  Future<void> setSleepModeAutoTrigger(SleepModeAutoTrigger trigger) =>
      _setValue(() => sleepModeAutoTrigger = trigger);

  Future<void> setTimerFadeOutDurationSeconds(int seconds) =>
      _setValue(() => timerFadeOutDurationSeconds = seconds.clamp(10, 600));

  Future<void> setSoftTransitionFadeEnabled(
    bool enabled, {
    Future<void> Function()? afterSave,
  }) => _setValue(
    () => softTransitionFadeEnabled = enabled,
    afterSave: afterSave,
    applyWhenUnchanged: true,
  );

  Future<void> setResumeOnHeadphoneReconnect(
    bool enabled, {
    Future<void> Function()? afterSave,
  }) => _setValue(
    () => resumeOnHeadphoneReconnect = enabled,
    afterSave: afterSave,
    applyWhenUnchanged: true,
  );

  Future<void> setWindowsAudioOutputDeviceId(
    String? deviceId, {
    Future<void> Function()? afterSave,
  }) {
    final normalized = deviceId?.trim();
    final effective = normalized == null || normalized.isEmpty
        ? null
        : normalized;
    return _setValue(
      () => windowsAudioOutputDeviceId = effective,
      afterSave: afterSave,
      applyWhenUnchanged: true,
    );
  }

  Future<void> setRememberWorkEffectsEnabled(bool enabled) =>
      _setValue(() => rememberWorkEffectsEnabled = enabled);

  Future<void> _setValue(
    void Function() update, {
    Future<void> Function()? afterSave,
    bool applyWhenUnchanged = false,
  }) => _change(
    () async => update(),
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
    void complete() {
      _activeQueueCount--;
      if (trackPendingWrite) _pendingWrites.remove(operation);
    }

    _writeTail = operation.then<void>(
      (_) => complete(),
      onError: (Object _, StackTrace _) => complete(),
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
    windowsCloseBehavior = snapshot.windowsCloseBehavior;
    windowsLaunchAtStartup = snapshot.windowsLaunchAtStartup;
    windowsAudioOutputDeviceId = snapshot.windowsAudioOutputDeviceId;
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
    asmrDownloadGroups = snapshot.asmrDownloadGroups;
    asmrDownloadSpeedLimitMB = snapshot.asmrDownloadSpeedLimitMB;
    asmrDownloadSaveCover = snapshot.asmrDownloadSaveCover;
    asmrDownloadFolderNameFields = snapshot.asmrDownloadFolderNameFields;
    audioDeviceDisconnectBehavior = snapshot.audioDeviceDisconnectBehavior;
    audioFocusStrategy = snapshot.audioFocusStrategy;
    transientAudioFocusLossBehavior = snapshot.transientAudioFocusLossBehavior;
    interruptionResumeBehavior = snapshot.interruptionResumeBehavior;
    sleepModeAutoTrigger = snapshot.sleepModeAutoTrigger;
    timerFadeOutDurationSeconds = snapshot.timerFadeOutDurationSeconds;
    softTransitionFadeEnabled = snapshot.softTransitionFadeEnabled;
    resumeOnHeadphoneReconnect = snapshot.resumeOnHeadphoneReconnect;
    rememberWorkEffectsEnabled = snapshot.rememberWorkEffectsEnabled;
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

  Future<int> mergeCustomEqPresets(
    List<Map<String, Object?>> incomingPresets,
  ) async {
    if (incomingPresets.isEmpty) return 0;
    var merged = 0;
    await _change(() async {
      final decoded = _decodeEqPresets(incomingPresets);
      if (decoded.isEmpty) return;
      final existingIds = customEqPresets.map((p) => p.id).toSet();
      final added = <EqPreset>[];
      for (final preset in decoded) {
        if (existingIds.add(preset.id)) {
          added.add(preset);
        }
      }
      if (added.isEmpty) return;
      customEqPresets = List<EqPreset>.unmodifiable([
        ...customEqPresets,
        ...added,
      ]);
      merged = added.length;
    });
    return merged;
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
    // SettingsState freezes changed lists. Retain identity for unchanged selectors.
    List<T> reuse<T>(List<T> old, List<T> current) =>
        listEquals(old, current) ? old : current;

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
      pinnedLibraryPaths: reuse(
        previous.pinnedLibraryPaths,
        pinnedLibraryPaths,
      ),
      librarySearchHistory: reuse(
        previous.librarySearchHistory,
        librarySearchHistory,
      ),
      asmrSearchHistory: reuse(previous.asmrSearchHistory, asmrSearchHistory),
      playlistSortCriterion: playlistSortCriterion,
      playlistSortAscending: playlistSortAscending,
      playlistGroupByLibrary: playlistGroupByLibrary,
      pinnedPlaylistSessionIds: reuse(
        previous.pinnedPlaylistSessionIds,
        pinnedPlaylistSessionIds,
      ),
      customEqPresets: reuse(previous.customEqPresets, customEqPresets),
      maxCacheBytes: maxCacheBytes,
      asmrPlaybackCacheEnabled: asmrPlaybackCacheEnabled,
      recordPlaybackProgress: recordPlaybackProgress,
      windowsCloseBehavior: windowsCloseBehavior,
      windowsLaunchAtStartup: windowsLaunchAtStartup,
      windowsAudioOutputDeviceId: windowsAudioOutputDeviceId,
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
      asmrDownloadGroups: asmrDownloadGroups,
      asmrDownloadSpeedLimitMB: asmrDownloadSpeedLimitMB,
      asmrDownloadSaveCover: asmrDownloadSaveCover,
      asmrDownloadFolderNameFields: reuse(
        previous.asmrDownloadFolderNameFields,
        asmrDownloadFolderNameFields,
      ),
      audioDeviceDisconnectBehavior: audioDeviceDisconnectBehavior,
      audioFocusStrategy: audioFocusStrategy,
      transientAudioFocusLossBehavior: transientAudioFocusLossBehavior,
      interruptionResumeBehavior: interruptionResumeBehavior,
      reduceAnimations: reduceAnimations,
      sleepModeAutoTrigger: sleepModeAutoTrigger,
      timerFadeOutDurationSeconds: timerFadeOutDurationSeconds,
      softTransitionFadeEnabled: softTransitionFadeEnabled,
      resumeOnHeadphoneReconnect: resumeOnHeadphoneReconnect,
      rememberWorkEffectsEnabled: rememberWorkEffectsEnabled,
      isInitialized: isInitialized,
    );
  }

  Future<void> dispose() async {
    await _writeTail;
    await slice.dispose();
  }
}
