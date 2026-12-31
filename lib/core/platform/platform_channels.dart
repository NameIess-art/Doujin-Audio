/// Channel names and method names for all platform channel communication.
///
/// These constants are the single source of truth for Dart↔Kotlin protocol strings.
/// Keep them in sync with the Kotlin side (MainActivity.kt and NativePlaybackBridge.kt).
library;

enum WindowsWindowCommand { drag, minimize, toggleMaximized, close, systemMenu }

abstract final class NetworkChannel {
  static const String name = 'doujin_audio/network';
}

abstract final class NetworkMethod {
  static const String resolveSystemProxy = 'resolveSystemProxy';
  static const String setLanSharing = 'setLanSharing';
  static const String applyNetworkRoute = 'applyNetworkRoute';
}

// ---------------------------------------------------------------------------
// Channel names
// ---------------------------------------------------------------------------
abstract final class NativePlaybackChannel {
  static const String name = 'doujin_audio/native_playback';
  static const String eventName = 'doujin_audio/native_playback/events';
}

abstract final class AppLifecycleChannel {
  static const String name = 'doujin_audio/app_lifecycle';
}

abstract final class AppLifecycleMethod {
  static const String takePlaybackDetail = 'takePlaybackDetail';
  static const String playbackDetailAvailable = 'playbackDetailAvailable';
  static const String syncWidgetCover = 'syncWidgetCover';
  static const String terminateForPendingRestore = 'terminateForPendingRestore';
  static const String syncAppTheme = 'syncAppTheme';
  static const String syncTrayMenu = 'syncTrayMenu';
  static const String getSystemAccentColor = 'getSystemAccentColor';
  static const String setImmersiveMode = 'setImmersiveMode';
}

abstract final class PowerChannel {
  static const String name = 'doujin_audio/power';
}

abstract final class FileCacheChannel {
  static const String name = 'doujin_audio/file_cache';
  static const String scanEvents = 'doujin_audio/file_cache/scan_events';
}

abstract final class SubtitleOverlayChannel {
  static const String name = 'doujin_audio/subtitle_overlay';
}

abstract final class NotificationsChannel {
  static const String name = 'doujin_audio/notifications';
}

abstract final class UpdateChannel {
  static const String name = 'doujin_audio/update';
}

abstract final class VideoDisplayChannel {
  static const String name = 'doujin_audio/video_display';
}

abstract final class WindowsDesktopChannel {
  static const String name = 'doujin_audio/windows_desktop';
}

// ---------------------------------------------------------------------------
// Method names — native_playback
// ---------------------------------------------------------------------------
abstract final class NativePlaybackMethod {
  static const String prepareSession = 'prepareSession';
  static const String play = 'play';
  static const String pause = 'pause';
  static const String stop = 'stop';
  static const String seek = 'seek';
  static const String setVolume = 'setVolume';
  static const String setSpeed = 'setSpeed';
  static const String setTemporarySpeed = 'setTemporarySpeed';
  static const String setRepeatOne = 'setRepeatOne';
  static const String updateQueue = 'updateQueue';
  static const String updateArtwork = 'updateArtwork';
  static const String updatePlaybackSubtitle = 'updatePlaybackSubtitle';
  static const String setAudioEffects = 'setAudioEffects';
  static const String setAbLoop = 'setAbLoop';
  static const String setFadeMultiplier = 'setFadeMultiplier';
  static const String setStopAfterCurrentTrack = 'setStopAfterCurrentTrack';
  static const String removeSession = 'removeSession';
  static const String pauseAll = 'pauseAll';
  static const String clearAll = 'clearAll';
  static const String setPlaybackBehavior = 'setPlaybackBehavior';
  static const String snapshot = 'snapshot';
}

abstract final class VideoDisplayMethod {
  static const String beginBrightnessControl = 'beginBrightnessControl';
  static const String setBrightness = 'setBrightness';
  static const String endBrightnessControl = 'endBrightnessControl';
}

// ---------------------------------------------------------------------------
// Method names — power
// ---------------------------------------------------------------------------
abstract final class PowerMethod {
  static const String syncPlaybackTimerAlarms = 'syncPlaybackTimerAlarms';
  static const String canManageAllFilesAccess = 'canManageAllFilesAccess';
  static const String openManageAllFilesAccessSettings =
      'openManageAllFilesAccessSettings';
  static const String isIgnoringBatteryOptimizations =
      'isIgnoringBatteryOptimizations';
  static const String openBatteryOptimizationSettings =
      'openBatteryOptimizationSettings';
  static const String openBackgroundRunSettings = 'openBackgroundRunSettings';
  static const String canPostNotifications = 'canPostNotifications';
  static const String openNotificationSettings = 'openNotificationSettings';
  static const String canScheduleExactAlarms = 'canScheduleExactAlarms';
  static const String openExactAlarmSettings = 'openExactAlarmSettings';
  static const String getNativeTimerRuntimeState = 'getNativeTimerRuntimeState';
  static const String getBackgroundRunDiagnostics =
      'getBackgroundRunDiagnostics';
  static const String executeTimerExpiredNow = 'executeTimerExpiredNow';
  static const String executeAutoResumeNow = 'executeAutoResumeNow';
  static const String setKeepScreenOn = 'setKeepScreenOn';
}

// ---------------------------------------------------------------------------
// Method names — file_cache
// ---------------------------------------------------------------------------
abstract final class FileCacheMethod {
  static const String discoverRootImages = 'discoverRootImages';
  static const String resolveTrackCover = 'resolveTrackCover';
  static const String cacheWorkImage = 'cacheWorkImage';
  static const String createImageThumbnail = 'createImageThumbnail';
  static const String discoverWorkSourcePaths = 'discoverWorkSourcePaths';
  static const String resolveTrackSubtitle = 'resolveTrackSubtitle';
  static const String checkTrackSubtitles = 'checkTrackSubtitles';
  static const String listTrackSubtitles = 'listTrackSubtitles';
  static const String writeTrackSubtitle = 'writeTrackSubtitle';
  static const String resolveVideoFrame = 'resolveVideoFrame';
  static const String resolveMediaDuration = 'resolveMediaDuration';
  static const String resolveMediaDurations = 'resolveMediaDurations';
  static const String cacheFromUri = 'cacheFromUri';
  static const String scanFolder = 'scanFolder';
  static const String startFolderScan = 'startFolderScan';
  static const String acknowledgeFolderScanChunk = 'acknowledgeFolderScanChunk';
  static const String cancelFolderScan = 'cancelFolderScan';
  static const String listChildFolders = 'listChildFolders';
  static const String renameDocument = 'renameDocument';
  static const String reconcilePersistedUriPermissions =
      'reconcilePersistedUriPermissions';
  static const String readJsonDocument = 'readJsonDocument';
  static const String writeJsonDocument = 'writeJsonDocument';
  static const String deleteJsonDocument = 'deleteJsonDocument';
  static const String writeFileBytesToFolder = 'writeFileBytesToFolder';
  static const String documentPathExists = 'documentPathExists';
  static const String openContainingFolder = 'openContainingFolder';
  static const String resolveDocumentFileSystemPath =
      'resolveDocumentFileSystemPath';
  static const String createArchiveEntry = 'createArchiveEntry';
  static const String rollbackArchiveEntry = 'rollbackArchiveEntry';
  static const String ensureFolderPath = 'ensureFolderPath';
  static const String copyFileToFolder = 'copyFileToFolder';
  static const String exportFile = 'exportFile';
  static const String deleteDocumentPath = 'deleteDocumentPath';
  static const String getStorageUsage = 'getStorageUsage';
  static const String pickAudioFiles = 'pickAudioFiles';
  static const String pickAudioFolder = 'pickAudioFolder';
  static const String discoverWorkTexts = 'discoverWorkTexts';
  static const String openLanDocument = 'openLanDocument';
  static const String readLanDocument = 'readLanDocument';
  static const String closeLanDocument = 'closeLanDocument';
  static const String readDocumentBytes = 'readDocumentBytes';
  static const String stageWorkPdf = 'stageWorkPdf';
  static const String cancelWorkPdf = 'cancelWorkPdf';
}

abstract final class SubtitleOverlayMethod {
  static const String canDrawOverlays = 'canDrawOverlays';
  static const String openOverlaySettings = 'openOverlaySettings';
  static const String startOverlay = 'startOverlay';
  static const String stopOverlay = 'stopOverlay';
  static const String updateSubtitle = 'updateSubtitle';
  static const String updateStyle = 'updateStyle';
  static const String getWindowWidth = 'getWindowWidth';
  static const String windowWidthChanged = 'windowWidthChanged';
}

// ---------------------------------------------------------------------------
// Method names — notifications
// ---------------------------------------------------------------------------
abstract final class NotificationsMethod {
  static const String syncUnifiedPlaybackNotifications =
      'syncUnifiedPlaybackNotifications';
  static const String clearUnifiedPlaybackNotifications =
      'clearUnifiedPlaybackNotifications';
}

// ---------------------------------------------------------------------------
// Method names — update
// ---------------------------------------------------------------------------
abstract final class UpdateMethod {
  static const String getAppVersion = 'getAppVersion';
  static const String canInstallUnknownApps = 'canInstallUnknownApps';
  static const String openInstallPermissionSettings =
      'openInstallPermissionSettings';
  static const String openReleasePage = 'openReleasePage';
  static const String installApk = 'installApk';
  static const String installWindowsUpdate = 'installWindowsUpdate';
}
