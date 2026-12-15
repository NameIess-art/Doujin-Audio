import 'package:flutter/foundation.dart';

import '../../../core/app_language.dart';
import '../../../core/network/network_route_settings.dart';
import '../../../core/translation/translation_service_settings.dart';
import '../../../core/immutable_collections.dart';
import '../../../core/media/cover_image_resolution.dart';
import '../../../core/ui/visual_settings_providers.dart'
    show WorkLibraryDisplayMode;
import '../../asmr/domain/asmr_download.dart';
import '../../library/domain/library_node.dart';
import '../../player/application/subtitle_model_store.dart';
import '../../player/domain/audio_effects.dart';

export '../../../core/media/cover_image_resolution.dart';
export '../../../core/translation/translation_service_settings.dart';
export '../../../core/ui/visual_settings_providers.dart'
    show WorkLibraryDisplayMode;
export '../../library/domain/library_node.dart'
    show LibrarySortCriterion, WorkNameDisplay;

enum StartupPage { asmrOne, library, playlist, my, settings }

enum ListeningChartStyle { bar, heatmap }

enum AudioDeviceDisconnectBehavior { pause, continuePlayback }

enum AudioFocusStrategy { standard, mixWithOthers }

enum TransientAudioFocusLossBehavior { duck, pause }

enum InterruptionResumeBehavior { stayPaused, resume }

enum SleepModeAutoTrigger { manual, afterPlayback5min, afterCountdown5min }

enum PlaylistSortCriterion {
  name,
  voiceActor,
  releaseDate,
  addedAt,
  playbackTime,
}

@immutable
class SettingsState {
  SettingsState({
    this.networkRouteSettings = const NetworkRouteSettings(),
    this.translationSettings = const TranslationServiceSettings(),
    this.selectedAsrModelId = SubtitleModelStore.defaultAsrModelId,
    this.asmrApiDomain = 'https://api.asmr-300.com',
    this.autoCheckUpdates = false,
    this.dlsiteMetadataLanguage = ContentLanguagePreference.followPage,
    this.librarySortCriterion = LibrarySortCriterion.name,
    this.librarySortAscending = true,
    this.libraryGroupByLibrary = false,
    List<String> pinnedLibraryPaths = const <String>[],
    List<String> librarySearchHistory = const <String>[],
    List<String> asmrSearchHistory = const <String>[],
    this.playlistSortCriterion = PlaylistSortCriterion.name,
    this.playlistSortAscending = true,
    this.playlistGroupByLibrary = false,
    List<String> pinnedPlaylistSessionIds = const <String>[],
    List<EqPreset> customEqPresets = const <EqPreset>[],
    this.maxCacheBytes = 300 * 1024 * 1024,
    this.asmrPlaybackCacheEnabled = true,
    this.recordPlaybackProgress = true,
    this.privatePlayback = false,
    this.headphonesOnly = false,
    this.allowVideoPlayback = true,
    this.hapticFeedbackEnabled = true,
    this.showLocalLibrary = true,
    this.showAsmrOne = true,
    this.showMyPage = true,
    this.workNameDisplay = WorkNameDisplay.workTitle,
    this.workLibraryDisplayMode = WorkLibraryDisplayMode.list,
    this.listeningChartStyle = ListeningChartStyle.bar,
    this.startupPage = StartupPage.library,
    this.coverImageResolution = CoverImageResolution.balanced,
    this.preferEmbeddedCover = false,
    this.audioWaveformEnabled = false,
    this.asmrDownloadDestinationRoot,
    this.asmrDownloadConflictPolicy = AsmrDownloadConflictPolicy.overwrite,
    this.asmrDownloadRetryCount = kDefaultAsmrDownloadRetryCount,
    this.asmrDownloadThreadCount = kDefaultAsmrDownloadThreadCount,
    this.asmrDownloadSaveMetadata = true,
    this.asmrDownloadSaveCover = true,
    List<AsmrDownloadFolderNameField> asmrDownloadFolderNameFields =
        kDefaultAsmrDownloadFolderNameFields,
    this.audioDeviceDisconnectBehavior = AudioDeviceDisconnectBehavior.pause,
    this.audioFocusStrategy = AudioFocusStrategy.standard,
    this.transientAudioFocusLossBehavior = TransientAudioFocusLossBehavior.duck,
    this.interruptionResumeBehavior = InterruptionResumeBehavior.resume,
    this.sleepModeAutoTrigger = SleepModeAutoTrigger.manual,
    this.reduceAnimations = false,
    this.isInitialized = false,
  }) : pinnedLibraryPaths = immutableList(pinnedLibraryPaths),
       librarySearchHistory = immutableList(librarySearchHistory),
       asmrSearchHistory = immutableList(asmrSearchHistory),
       pinnedPlaylistSessionIds = immutableList(pinnedPlaylistSessionIds),
       customEqPresets = immutableList(customEqPresets),
       asmrDownloadFolderNameFields = immutableList(
         asmrDownloadFolderNameFields,
       );

  final NetworkRouteSettings networkRouteSettings;
  final TranslationServiceSettings translationSettings;
  final String selectedAsrModelId;
  final String asmrApiDomain;
  final bool autoCheckUpdates;
  final ContentLanguagePreference dlsiteMetadataLanguage;
  final LibrarySortCriterion librarySortCriterion;
  final bool librarySortAscending;
  final bool libraryGroupByLibrary;
  final List<String> pinnedLibraryPaths;
  final List<String> librarySearchHistory;
  final List<String> asmrSearchHistory;
  final PlaylistSortCriterion playlistSortCriterion;
  final bool playlistSortAscending;
  final bool playlistGroupByLibrary;
  final List<String> pinnedPlaylistSessionIds;
  final List<EqPreset> customEqPresets;
  final int maxCacheBytes;
  final bool asmrPlaybackCacheEnabled;
  final bool recordPlaybackProgress;
  final bool privatePlayback;
  final bool headphonesOnly;
  final bool allowVideoPlayback;
  final bool hapticFeedbackEnabled;
  final bool showLocalLibrary;
  final bool showAsmrOne;
  final bool showMyPage;
  final WorkNameDisplay workNameDisplay;
  final WorkLibraryDisplayMode workLibraryDisplayMode;
  final ListeningChartStyle listeningChartStyle;
  final StartupPage startupPage;
  final CoverImageResolution coverImageResolution;
  final bool preferEmbeddedCover;
  final bool audioWaveformEnabled;
  final String? asmrDownloadDestinationRoot;
  final AsmrDownloadConflictPolicy asmrDownloadConflictPolicy;
  final int asmrDownloadRetryCount;
  final int asmrDownloadThreadCount;
  final bool asmrDownloadSaveMetadata;
  final bool asmrDownloadSaveCover;
  final List<AsmrDownloadFolderNameField> asmrDownloadFolderNameFields;
  final AudioDeviceDisconnectBehavior audioDeviceDisconnectBehavior;
  final AudioFocusStrategy audioFocusStrategy;
  final TransientAudioFocusLossBehavior transientAudioFocusLossBehavior;
  final InterruptionResumeBehavior interruptionResumeBehavior;
  final SleepModeAutoTrigger sleepModeAutoTrigger;
  final bool reduceAnimations;
  final bool isInitialized;

  @override
  bool operator ==(Object other) {
    return other is SettingsState &&
        other.networkRouteSettings == networkRouteSettings &&
        other.translationSettings == translationSettings &&
        other.selectedAsrModelId == selectedAsrModelId &&
        other.asmrApiDomain == asmrApiDomain &&
        other.autoCheckUpdates == autoCheckUpdates &&
        other.dlsiteMetadataLanguage == dlsiteMetadataLanguage &&
        other.librarySortCriterion == librarySortCriterion &&
        other.librarySortAscending == librarySortAscending &&
        other.libraryGroupByLibrary == libraryGroupByLibrary &&
        listEquals(other.pinnedLibraryPaths, pinnedLibraryPaths) &&
        listEquals(other.librarySearchHistory, librarySearchHistory) &&
        listEquals(other.asmrSearchHistory, asmrSearchHistory) &&
        other.playlistSortCriterion == playlistSortCriterion &&
        other.playlistSortAscending == playlistSortAscending &&
        other.playlistGroupByLibrary == playlistGroupByLibrary &&
        listEquals(other.pinnedPlaylistSessionIds, pinnedPlaylistSessionIds) &&
        listEquals(other.customEqPresets, customEqPresets) &&
        other.maxCacheBytes == maxCacheBytes &&
        other.asmrPlaybackCacheEnabled == asmrPlaybackCacheEnabled &&
        other.recordPlaybackProgress == recordPlaybackProgress &&
        other.privatePlayback == privatePlayback &&
        other.headphonesOnly == headphonesOnly &&
        other.allowVideoPlayback == allowVideoPlayback &&
        other.hapticFeedbackEnabled == hapticFeedbackEnabled &&
        other.showLocalLibrary == showLocalLibrary &&
        other.showAsmrOne == showAsmrOne &&
        other.showMyPage == showMyPage &&
        other.workNameDisplay == workNameDisplay &&
        other.workLibraryDisplayMode == workLibraryDisplayMode &&
        other.listeningChartStyle == listeningChartStyle &&
        other.startupPage == startupPage &&
        other.coverImageResolution == coverImageResolution &&
        other.preferEmbeddedCover == preferEmbeddedCover &&
        other.audioWaveformEnabled == audioWaveformEnabled &&
        other.asmrDownloadDestinationRoot == asmrDownloadDestinationRoot &&
        other.asmrDownloadConflictPolicy == asmrDownloadConflictPolicy &&
        other.asmrDownloadRetryCount == asmrDownloadRetryCount &&
        other.asmrDownloadThreadCount == asmrDownloadThreadCount &&
        other.asmrDownloadSaveMetadata == asmrDownloadSaveMetadata &&
        other.asmrDownloadSaveCover == asmrDownloadSaveCover &&
        listEquals(
          other.asmrDownloadFolderNameFields,
          asmrDownloadFolderNameFields,
        ) &&
        other.audioDeviceDisconnectBehavior == audioDeviceDisconnectBehavior &&
        other.audioFocusStrategy == audioFocusStrategy &&
        other.transientAudioFocusLossBehavior ==
            transientAudioFocusLossBehavior &&
        other.interruptionResumeBehavior == interruptionResumeBehavior &&
        other.sleepModeAutoTrigger == sleepModeAutoTrigger &&
        other.reduceAnimations == reduceAnimations &&
        other.isInitialized == isInitialized;
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    networkRouteSettings,
    translationSettings,
    selectedAsrModelId,
    asmrApiDomain,
    autoCheckUpdates,
    dlsiteMetadataLanguage,
    librarySortCriterion,
    librarySortAscending,
    libraryGroupByLibrary,
    Object.hashAll(pinnedLibraryPaths),
    Object.hashAll(librarySearchHistory),
    Object.hashAll(asmrSearchHistory),
    playlistSortCriterion,
    playlistSortAscending,
    playlistGroupByLibrary,
    Object.hashAll(pinnedPlaylistSessionIds),
    Object.hashAll(customEqPresets),
    maxCacheBytes,
    asmrPlaybackCacheEnabled,
    recordPlaybackProgress,
    privatePlayback,
    headphonesOnly,
    allowVideoPlayback,
    hapticFeedbackEnabled,
    showLocalLibrary,
    showAsmrOne,
    showMyPage,
    workNameDisplay,
    workLibraryDisplayMode,
    listeningChartStyle,
    startupPage,
    coverImageResolution,
    preferEmbeddedCover,
    audioWaveformEnabled,
    asmrDownloadDestinationRoot,
    asmrDownloadConflictPolicy,
    asmrDownloadRetryCount,
    asmrDownloadThreadCount,
    asmrDownloadSaveMetadata,
    asmrDownloadSaveCover,
    Object.hashAll(asmrDownloadFolderNameFields),
    audioDeviceDisconnectBehavior,
    audioFocusStrategy,
    transientAudioFocusLossBehavior,
    interruptionResumeBehavior,
    sleepModeAutoTrigger,
    reduceAnimations,
    isInitialized,
  ]);
}
