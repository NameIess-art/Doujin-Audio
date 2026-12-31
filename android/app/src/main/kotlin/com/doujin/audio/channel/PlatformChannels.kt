package com.doujin.audio.channel

internal object PlatformChannelNames {
    const val APP_LIFECYCLE = "doujin_audio/app_lifecycle"
    const val FILE_CACHE = "doujin_audio/file_cache"
    const val FILE_CACHE_SCAN_EVENTS = "doujin_audio/file_cache/scan_events"
    const val NATIVE_PLAYBACK = "doujin_audio/native_playback"
    const val NATIVE_PLAYBACK_EVENTS = "doujin_audio/native_playback/events"
    const val NETWORK = "doujin_audio/network"
    const val POWER = "doujin_audio/power"
    const val SUBTITLE_OVERLAY = "doujin_audio/subtitle_overlay"
    const val UPDATE = "doujin_audio/update"
    const val VIDEO_DISPLAY = "doujin_audio/video_display"
}

internal object NativePlaybackMethods {
    const val READ_USAGE = "readUsage"
    const val ACKNOWLEDGE_USAGE = "acknowledgeUsage"
    const val RESET_USAGE = "resetUsage"
    const val PREPARE_SESSION = "prepareSession"
    const val PLAY = "play"
    const val PAUSE = "pause"
    const val STOP = "stop"
    const val SEEK = "seek"
    const val SET_VOLUME = "setVolume"
    const val SET_SPEED = "setSpeed"
    const val SET_TEMPORARY_SPEED = "setTemporarySpeed"
    const val SET_REPEAT_ONE = "setRepeatOne"
    const val UPDATE_QUEUE = "updateQueue"
    const val UPDATE_ARTWORK = "updateArtwork"
    const val UPDATE_PLAYBACK_SUBTITLE = "updatePlaybackSubtitle"
    const val SET_AUDIO_EFFECTS = "setAudioEffects"
    const val SET_AB_LOOP = "setAbLoop"
    const val SET_FADE_MULTIPLIER = "setFadeMultiplier"
    const val SET_STOP_AFTER_CURRENT_TRACK = "setStopAfterCurrentTrack"
    const val REMOVE_SESSION = "removeSession"
    const val PAUSE_ALL = "pauseAll"
    const val CLEAR_ALL = "clearAll"
    const val SET_PLAYBACK_BEHAVIOR = "setPlaybackBehavior"
    const val SNAPSHOT = "snapshot"
}

internal object NetworkMethods {
    const val RESOLVE_SYSTEM_PROXY = "resolveSystemProxy"
    const val SET_LAN_SHARING = "setLanSharing"
    const val APPLY_NETWORK_ROUTE = "applyNetworkRoute"
}

internal object AppLifecycleMethods {
    const val TAKE_PLAYBACK_DETAIL = "takePlaybackDetail"
    const val PLAYBACK_DETAIL_AVAILABLE = "playbackDetailAvailable"
    const val SYNC_WIDGET_COVER = "syncWidgetCover"
    const val TERMINATE_FOR_PENDING_RESTORE = "terminateForPendingRestore"
    const val SYNC_APP_THEME = "syncAppTheme"
    const val GET_SYSTEM_ACCENT_COLOR = "getSystemAccentColor"
    const val SET_IMMERSIVE_MODE = "setImmersiveMode"
}

internal object VideoDisplayMethods {
    const val BEGIN_BRIGHTNESS_CONTROL = "beginBrightnessControl"
    const val SET_BRIGHTNESS = "setBrightness"
    const val END_BRIGHTNESS_CONTROL = "endBrightnessControl"
}

internal object PowerMethods {
    const val CAN_MANAGE_ALL_FILES_ACCESS = "canManageAllFilesAccess"
    const val CAN_POST_NOTIFICATIONS = "canPostNotifications"
    const val CAN_SCHEDULE_EXACT_ALARMS = "canScheduleExactAlarms"
    const val EXECUTE_AUTO_RESUME_NOW = "executeAutoResumeNow"
    const val EXECUTE_TIMER_EXPIRED_NOW = "executeTimerExpiredNow"
    const val GET_NATIVE_TIMER_RUNTIME_STATE = "getNativeTimerRuntimeState"
    const val GET_BACKGROUND_RUN_DIAGNOSTICS = "getBackgroundRunDiagnostics"
    const val IS_IGNORING_BATTERY_OPTIMIZATIONS = "isIgnoringBatteryOptimizations"
    const val OPEN_BACKGROUND_RUN_SETTINGS = "openBackgroundRunSettings"
    const val OPEN_BATTERY_OPTIMIZATION_SETTINGS = "openBatteryOptimizationSettings"
    const val OPEN_EXACT_ALARM_SETTINGS = "openExactAlarmSettings"
    const val OPEN_MANAGE_ALL_FILES_ACCESS_SETTINGS = "openManageAllFilesAccessSettings"
    const val OPEN_NOTIFICATION_SETTINGS = "openNotificationSettings"
    const val SYNC_PLAYBACK_TIMER_ALARMS = "syncPlaybackTimerAlarms"
    const val SET_KEEP_SCREEN_ON = "setKeepScreenOn"
}

internal object UpdateMethods {
    const val CAN_INSTALL_UNKNOWN_APPS = "canInstallUnknownApps"
    const val GET_APP_VERSION = "getAppVersion"
    const val INSTALL_APK = "installApk"
    const val OPEN_INSTALL_PERMISSION_SETTINGS = "openInstallPermissionSettings"
    const val OPEN_RELEASE_PAGE = "openReleasePage"
}

internal object SubtitleOverlayMethods {
    const val CAN_DRAW_OVERLAYS = "canDrawOverlays"
    const val OPEN_OVERLAY_SETTINGS = "openOverlaySettings"
    const val START_OVERLAY = "startOverlay"
    const val STOP_OVERLAY = "stopOverlay"
    const val UPDATE_STYLE = "updateStyle"
    const val UPDATE_SUBTITLE = "updateSubtitle"
}

internal object FileCacheMethods {
    const val CACHE_WORK_IMAGE = "cacheWorkImage"
    const val CREATE_IMAGE_THUMBNAIL = "createImageThumbnail"
    const val DISCOVER_WORK_SOURCE_PATHS = "discoverWorkSourcePaths"
    const val CACHE_FROM_URI = "cacheFromUri"
    const val COPY_FILE_TO_FOLDER = "copyFileToFolder"
    const val DELETE_DOCUMENT_PATH = "deleteDocumentPath"
    const val DELETE_JSON_DOCUMENT = "deleteJsonDocument"
    const val DISCOVER_ROOT_IMAGES = "discoverRootImages"
    const val DOCUMENT_PATH_EXISTS = "documentPathExists"
    const val RESOLVE_DOCUMENT_FILE_SYSTEM_PATH = "resolveDocumentFileSystemPath"
    const val GET_STORAGE_USAGE = "getStorageUsage"
    const val CREATE_ARCHIVE_ENTRY = "createArchiveEntry"
    const val ROLLBACK_ARCHIVE_ENTRY = "rollbackArchiveEntry"
    const val ENSURE_FOLDER_PATH = "ensureFolderPath"
    const val EXPORT_FILE = "exportFile"
    const val LIST_CHILD_FOLDERS = "listChildFolders"
    const val PICK_AUDIO_FILES = "pickAudioFiles"
    const val PICK_AUDIO_FOLDER = "pickAudioFolder"
    const val READ_JSON_DOCUMENT = "readJsonDocument"
    const val RECONCILE_PERSISTED_URI_PERMISSIONS = "reconcilePersistedUriPermissions"
    const val RENAME_DOCUMENT = "renameDocument"
    const val RESOLVE_TRACK_COVER = "resolveTrackCover"
    const val RESOLVE_TRACK_SUBTITLE = "resolveTrackSubtitle"
    const val CHECK_TRACK_SUBTITLES = "checkTrackSubtitles"
    const val LIST_TRACK_SUBTITLES = "listTrackSubtitles"
    const val WRITE_TRACK_SUBTITLE = "writeTrackSubtitle"
    const val RESOLVE_VIDEO_FRAME = "resolveVideoFrame"
    const val RESOLVE_MEDIA_DURATION = "resolveMediaDuration"
    const val RESOLVE_MEDIA_DURATIONS = "resolveMediaDurations"
    const val SCAN_FOLDER = "scanFolder"
    const val START_FOLDER_SCAN = "startFolderScan"
    const val CANCEL_FOLDER_SCAN = "cancelFolderScan"
    const val ACKNOWLEDGE_FOLDER_SCAN_CHUNK = "acknowledgeFolderScanChunk"
    const val WRITE_JSON_DOCUMENT = "writeJsonDocument"
    const val WRITE_FILE_BYTES_TO_FOLDER = "writeFileBytesToFolder"
    const val DISCOVER_WORK_TEXTS = "discoverWorkTexts"
    const val OPEN_LAN_DOCUMENT = "openLanDocument"
    const val READ_LAN_DOCUMENT = "readLanDocument"
    const val CLOSE_LAN_DOCUMENT = "closeLanDocument"
    const val READ_DOCUMENT_BYTES = "readDocumentBytes"
    const val STAGE_WORK_PDF = "stageWorkPdf"
    const val CANCEL_WORK_PDF = "cancelWorkPdf"
}
