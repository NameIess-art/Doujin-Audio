@file:androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])

package com.doujin.audio.player.service

import com.doujin.audio.channel.*
import com.doujin.audio.common.*
import com.doujin.audio.common.network.NetworkRouteRuntime
import com.doujin.audio.player.common.*
import com.doujin.audio.player.notification.*
import com.doujin.audio.player.recovery.*
import com.doujin.audio.player.session.*
import com.doujin.audio.player.effects.NativePlaybackResumeFade
import com.doujin.audio.player.tile.PlaybackQuickSettingsTileService
import com.doujin.audio.player.tile.QuickSettingsTileSnapshot
import com.doujin.audio.player.video.*
import com.doujin.audio.player.widget.PlaybackWidget
import com.doujin.audio.storage.*

import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService

import java.util.concurrent.ConcurrentHashMap
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger


class NativePlaybackService : MediaSessionService() {
    companion object {
        private const val FOREGROUND_WATCHDOG_INTERVAL_MS = 4 * 60 * 1000L
        private const val FOREGROUND_IDLE_GRACE_PERIOD_MS = 15_000L
        private const val STATE_PERSISTENCE_INTERVAL_MS = 15 * 1000L
        private const val STATE_PERSISTENCE_SCREEN_OFF_INTERVAL_MS = 60 * 1000L
        private const val STATE_PERSISTENCE_DEBOUNCE_MS = 800L
        private const val PROGRESS_HEARTBEAT_INTERVAL_MS = 500L
        private const val FOREGROUND_PLAYBACK_UNAVAILABLE_ERROR =
            "Foreground playback is unavailable."
        private const val LOG_TAG = "NativePlaybackService"
        private val internalStartToken = UUID.randomUUID().toString()
        private val pendingCommandDeliveries = AtomicInteger(0)
        private val controllerListeners =
            ConcurrentHashMap<String, (NativePlaybackService?) -> Unit>()
        private val quickSettingsListeners =
            ConcurrentHashMap<String, () -> Unit>()

        @Volatile
        private var instance: NativePlaybackService? = null

        init {
            PlaybackWidget.controller = { controller()?.notificationHost }
        }

        internal val videoOutputSource = object : NativeVideoOutputSource {
            override fun current() = controller()?.videoHost
            override fun observe(ownerId: String, onChanged: () -> Unit) =
                addControllerListener(ownerId) { onChanged() }
            override fun removeObserver(ownerId: String) = removeControllerListener(ownerId)
        }

        fun controller(): NativePlaybackService? = instance?.takeIf {
            isPlaybackServiceControllerAvailable(
                instancePresent = true,
                stoppingForIdleExit = it.stoppingForIdleExit
            )
        }

        internal fun addControllerListener(
            ownerId: String,
            listener: (NativePlaybackService?) -> Unit
        ) {
            controllerListeners[ownerId] = listener
        }

        internal fun removeControllerListener(ownerId: String) {
            controllerListeners.remove(ownerId)
        }

        internal fun addQuickSettingsListener(ownerId: String, listener: () -> Unit) {
            quickSettingsListeners[ownerId] = listener
        }

        internal fun removeQuickSettingsListener(ownerId: String) {
            quickSettingsListeners.remove(ownerId)
        }

        internal fun notifyQuickSettingsListeners() {
            quickSettingsListeners.values.forEach { listener ->
                runCatching { listener() }
            }
        }

        internal fun publishController(service: NativePlaybackService?) {
            controllerListeners.values.forEach { listener ->
                runCatching { listener(service) }
            }
            notifyQuickSettingsListeners()
        }

        internal fun beginCommandDelivery() {
            pendingCommandDeliveries.incrementAndGet()
        }

        internal fun endCommandDelivery() {
            val remaining = pendingCommandDeliveries.updateAndGet { current ->
                (current - 1).coerceAtLeast(0)
            }
            if (remaining == 0) {
                controller()?.let { service ->
                    service.restoreCoordinator.onPendingCommandDeliveriesSettled()
                    service.syncForegroundState()
                }
            }
        }

        internal fun hasPendingCommandDelivery(): Boolean =
            pendingCommandDeliveries.get() > 0

        fun ensureStarted(
            context: Context,
            requireForegroundBootstrap: Boolean = false
        ): NativePlaybackService? = startNativePlaybackService(
            context, internalStartToken, requireForegroundBootstrap, ::controller
        )
    }

    private val usage by lazy {
        NativePlaybackUsageCheckpoint(
            ledger = NativePlaybackUsageLedger.get(this),
            handler = mainHandler,
            items = { sessionManager.usageItems() },
            isScreenInteractive = { progressHeartbeat.isScreenInteractive() },
            hasPlayback = ::hasPlaybackToKeepAlive
        )
    }
    fun readUsageAsync(complete: (Map<String, Any?>) -> Unit) =
        usage.readAsync { complete(it.toPlaybackResult("Failed to read playback usage.")) }

    fun acknowledgeUsageAsync(ids: Set<String>, complete: (Map<String, Any?>) -> Unit) =
        usage.acknowledgeAsync(ids) { complete(it.toPlaybackResult("Failed to acknowledge playback usage.")) }

    fun resetUsage(): Map<String, Any?> {
        usage.reset()
        return okResult(null)
    }

    private val sessionManager by lazy { NativePlaybackSessionManager(::createNativePlaybackSession) }
    private val timerExecution by lazy {
        NativePlaybackTimerExecution(
            setPauseAtEnd = { id, enabled ->
                sessionManager.get(id)?.let {
                    it.timerStopAfterCurrentTrack = enabled
                    it.syncPauseAtTrackEnd()
                }
            },
            restoreFade = { id -> sessionManager.get(id)?.applyFadeMultiplier(1f) },
            onAllTracksFinished = { generation ->
                PlaybackTimerAlarmScheduler.completeTimerStopAfterCurrentTracksAsync(applicationContext, generation)
            }
        )
    }
    private val timerResumeFade by lazy {
        NativePlaybackResumeFade(mainHandler) { id, multiplier ->
            sessionManager.get(id)?.applyFadeMultiplier(multiplier)
        }
    }
    private val documentPathResolver by lazy { DocumentPathResolver(applicationContext) }
    private val videoOutputs = playbackVideoOutputs { sessionManager.playerForSession(it) }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val retiredVideoSessions = NativeRetiredVideoSessions(mainHandler, videoOutputs) { session, error ->
        logWarn("retired_video_release_failed", session, error)
    }
    private val queuePreparation by lazy {
        NativePlaybackQueuePreparation(AndroidNativePlaybackQueuePreparationEnvironment(mainHandler))
    }
    @Volatile
    private var stoppingForIdleExit = false
    private var pendingIdleExit: Any? = null
    private var disconnectWindowIdleRunnable: Runnable? = null
    private val statePublisher by lazy {
        NativePlaybackStatePublisher(
            mainHandler = mainHandler,
            sessions = sessionManager,
            beforeSessionState = { videoOutputs.refreshSession(it) },
            afterSessionState = {
                progressHeartbeat.stopIfUnobserved()
                progressHeartbeat.ensure()
            }
        )
    }
    private val statePersistence: NativePlaybackStatePersistenceCoordinator by lazy {
        NativePlaybackStatePersistenceCoordinator(
            context = applicationContext,
            mainHandler = mainHandler,
            intervalMs = STATE_PERSISTENCE_INTERVAL_MS,
            debounceMs = STATE_PERSISTENCE_DEBOUNCE_MS,
            hasSessions = { sessionManager.isNotEmpty },
            hasActivePlayback = ::hasActivePlayback,
            storedSessions = { sessionManager.storedSnapshots(playbackRecovery.intendedSessionIds) },
            sessionRevisions = { sessionManager.allSessions.associate { it.sessionId to it.definitionRevision } },
            screenOffIntervalMs = STATE_PERSISTENCE_SCREEN_OFF_INTERVAL_MS,
            isScreenInteractive = progressHeartbeat::isScreenInteractive
        )
    }
    private val notificationHost: NativePlaybackNotificationHost by lazy {
        NativePlaybackNotificationHost(
            privatePlayback = { playbackBehavior.privatePlayback },
            service = this,
            transportIntent = { command, sessionId ->
                playbackTransportIntent(applicationContext, internalStartToken, command, sessionId)
            },
            onArtworkLoaded = ::onNotificationArtworkLoaded,
            mediaSessionHost = { mediaSessionHost },
            foregroundSession = ::foregroundSession,
            isPlaybackIntended = { playbackRecovery.isIntended(it) },
            isForegroundStarted = { foregroundCoordinator.isStarted },
            isPlayingOrRecovering = {
                hasActivePlayback() || playbackRecovery.shouldKeepAlive() || focusRecovery.hasPendingResume()
            },
            shouldKeepAlive = ::hasPlaybackToKeepAlive,
            isSuspended = { playbackSuspended },
            hasUiListeners = { statePublisher.hasListeners },
            lookupSession = { sessionManager.get(it) },
            play = { play(it) },
            pause = ::pauseFromMediaControls,
            skip = ::skipNotificationSession,
            onDismiss = ::handleNotificationDismiss,
            onIdle = { stopIdleServiceAfterRestore(restoreCoordinator.latestStartId, "idle_no_playback") },
            onActive = ::onActiveForegroundSync,
            syncWakeLocks = ::syncWakeLocks,
            publishSubtitleTarget = { id, path, installed -> statePublisher.publishSubtitleTarget(id, path, installed) },
            hasOtherActiveSession = { id -> sessionManager.activePlaybackSessionIds().any { it != id } },
            info = ::logInfo,
            warn = ::logWarn,
            seek = { sessionId, positionMs ->
                if (seek(sessionId, positionMs)["ok"] == true) sessionManager.get(sessionId) else null
            }
        )
    }
    private val playerFactory by lazy {
        NativePlayerFactory(
            context = this,
            resolveUriToPath = documentPathResolver::contentUriToFilePath,
            isCurrentPlayer = { id, player -> sessionManager.get(id)?.playerOrNull() === player },
            callbacks = sessionEvents
        )
    }
    internal val sessionEvents: NativePlayerEventCallbacks by lazy {
        NativePlaybackSessionEvents(
            sessions = sessionManager,
            usage = usage,
            timerExecution = timerExecution,
            playbackRecovery = playbackRecovery,
            focusRecovery = focusRecovery,
            notificationHost = notificationHost,
            foregroundCoordinator = foregroundCoordinator,
            statePublisher = statePublisher,
            statePersistence = statePersistence,
            isScreenInteractive = progressHeartbeat::isScreenInteractive,
            hasPlaybackToKeepAlive = ::hasPlaybackToKeepAlive,
            clearPlaybackIntent = ::clearPlaybackIntent,
            retireCompletedSession = { retireSession(it, "completed") },
            updateMediaSession = ::updateMediaSessionPlayer,
            syncForeground = ::syncForegroundState,
            logInfo = ::logInfo
        )
    }
    private val sessionRestorer by lazy {
        NativePlaybackSessionRestorer(
            getOrCreateSession = { sessionId ->
                sessionManager.getOrCreate(sessionId)
            },
            removeSession = { sessionId -> sessionManager.remove(sessionId) },
            focusSession = ::focusSession,
            playbackCacheDirectory = java.io.File(cacheDir, "asmr_playback_cache"),
            isStoredSessionCurrent = { NativePlaybackStateStore.sessionRevision(it.sessionId) == it.definitionRevision },
            logRestoreFailure = { sessionId, error ->
                logWarn("restore_session_failed sessionId=$sessionId error=${error.javaClass.simpleName}")
            }
        )
    }
    private val mediaSessionHost: NativeMediaSessionHost by lazy {
        NativeMediaSessionHost(
            privatePlayback = { playbackBehavior.privatePlayback },
            context = this,
            candidate = ::mediaSessionCandidate,
            subtitleFor = notificationHost::subtitleFor,
            onPlayerCommand = ::onMediaSessionPlayerCommand,
            onSetPlayWhenReady = ::onMediaSessionSetPlayWhenReady,
            onSessionCreated = ::addSession,
            onSessionReleased = ::removeSession,
            bitmapLoader = notificationHost.artworkLoader,
            logSecurityEvent = ::logSecurityEvent,
            logInfo = ::logInfo,
            logWarn = { message, error -> logWarn(message, error = error) }
        )
    }
    private val progressHeartbeat: NativePlaybackProgressHeartbeatCoordinator by lazy {
        NativePlaybackProgressHeartbeatCoordinator(
            host = object : NativePlaybackProgressHeartbeatHost {
                override fun shouldRunProgressHeartbeat(): Boolean =
                    statePublisher.hasListeners && sessionManager.hasProgressSessions

                override fun publishProgress(nowElapsedRealtimeMs: Long) {
                    statePublisher.publishProgress(nowElapsedRealtimeMs)
                }

                override fun onScreenInteractiveChanged(interactive: Boolean) {
                    videoOutputs.setScreenInteractive(interactive)
                    statePersistence.onScreenInteractiveChanged()
                    playbackRecovery.onScreenInteractiveChanged()
                    usage.reschedule()
                    if (hasPlaybackToKeepAlive()) {
                        logInfo("playback_power_event event=${if (interactive) "screen_on" else "screen_off"}")
                    }
                    if (interactive) {
                        onPlaybackWake("screen_on")
                        if (foregroundCoordinator.isStarted) foregroundCoordinator.startOrUpdate() else if (notificationHost.pausedSession != null) foregroundCoordinator.refreshPausedNotification()
                    } else if (hasPlaybackToKeepAlive()) statePersistence.persistNow()
                }

                override fun onDeviceIdleModeChanged(deviceIdle: Boolean) {
                    if (hasPlaybackToKeepAlive()) {
                        logInfo(
                            "playback_power_event event=${if (deviceIdle) "device_idle_entered" else "device_idle_exited"}"
                        )
                    }
                    if (!deviceIdle) onPlaybackWake("device_idle_exited")
                }
            },
            environment = AndroidNativePlaybackProgressHeartbeatEnvironment(this, mainHandler),
            screenOnIntervalMs = PROGRESS_HEARTBEAT_INTERVAL_MS
        )
    }
    private val restoreCoordinator: NativePlaybackRestoreCoordinator by lazy {
        NativePlaybackRestoreCoordinator(
            environment = AndroidNativePlaybackRestoreEnvironment(
                context = applicationContext,
                mainHandler = mainHandler
            ),
            prepareSessionsOnBackground = sessionRestorer::prepareQueues,
            discardPreparedSessions = sessionRestorer::discardPreparedQueues,
            onPlaybackBehaviorLoaded = { loaded ->
                if (!playbackBehaviorExplicitlySet && instance === this) {
                    applyPlaybackBehavior(loaded, persist = false)
                }
            },
            restoreSessions = sessionRestorer::restore,
            startBootstrap = foregroundCoordinator::startBootstrap,
            resetRestoreState = { playbackSuspended = false },
            completeRestore = { restoredSessionIds ->
                evictPlayersIfNeeded()
                restoredSessionIds.forEach { statePublisher.publishSessionState(it, includePositionChange = true) }
                progressHeartbeat.ensure()
                statePersistence.ensureTicker()
                statePersistence.persistNow()
                syncForegroundState()
                notificationHost.syncWidgetForDesktop()
            },
            sessionExists = sessionManager::contains,
            hasSessions = { sessionManager.isNotEmpty },
            hasPlaybackToKeepAlive = ::hasPlaybackToKeepAlive,
            hasPendingCommandDelivery = ::hasPendingCommandDelivery,
            stopIdleService = { startId, reason -> stopIdleServiceAfterRestore(startId, reason) },
            onMissingSessionsRestored = { restoredSessionIds ->
                restoredSessionIds.forEach { statePublisher.publishSessionState(it, includePositionChange = true) }
                evictPlayersIfNeeded()
                statePersistence.persistNow()
                notificationHost.syncWidgetForDesktop()
            },
            resumeRestartSession = ::resumeAfterServiceRestart,
            logInfo = ::logInfo,
            logWarn = { message, error -> logWarn("$message error=${error.javaClass.simpleName}") }
        )
    }

    var focusedSessionId: String?
        get() = sessionManager.focusedSessionId
        internal set(value) { sessionManager.focusedSessionId = value }
    private var playbackSuspended = false
    private val audioFocusController: NativeAudioFocusController by lazy {
        NativeAudioFocusController(
            context = applicationContext,
            handler = mainHandler,
            logInfo = ::logInfo,
            logWarn = { message, error -> logWarn(message, error = error) },
            onFocusChange = { focusRecovery.onFocusChange(it) }
        )
    }
    private val focusRecovery: NativePlaybackFocusRecoveryCoordinator by lazy {
        NativePlaybackFocusRecoveryCoordinator(
            host = object : NativePlaybackFocusRecoveryHost {
                override fun outputAllowed() = isPlaybackOutputAllowed()
                override val behavior: StoredPlaybackBehavior
                    get() = playbackBehavior
                override val playbackSuspended: Boolean
                    get() = this@NativePlaybackService.playbackSuspended
                override fun activePlaybackSessionIds(): List<String> =
                    sessionManager.activePlaybackSessionIds()
                override fun devicePauseTargets() = sessionManager.devicePauseTargets(
                    playbackRecovery::isIntended, foregroundCoordinator::isHoldingPlaybackStart
                )
                override fun devicePauseBatchTargets() =
                    sessionManager.devicePauseTargets(playbackRecovery::isIntended)
                override fun sessionExists(sessionId: String): Boolean =
                    sessionManager.contains(sessionId)
                override fun pause(sessionId: String) {
                    sessionManager.get(sessionId)?.let { session ->
                        session.pauseForAudioDeviceDisconnect()
                        sessionManager.updateProgressSession(sessionId)
                    }
                }
                override fun play(sessionId: String) {
                    sessionManager.get(sessionId)?.let { ensureFocusedPlayer(it).play() }
                }
                override fun focus(sessionId: String) = focusSession(sessionId)
                override fun resumeFromHeadphoneReconnect(sessionId: String): Boolean {
                    cancelDisconnectWindowIdleExit()
                    return this@NativePlaybackService.play(sessionId)["ok"] == true
                }
                override fun clearPlaybackIntent(sessionId: String) =
                    this@NativePlaybackService.clearPlaybackIntent(sessionId)
                override fun clearAllPlaybackRecovery() = playbackRecovery.clearAll()
                override fun applyFocusDuckMultiplier(multiplier: Float) {
                    sessionManager.applyFocusDuckMultiplier(multiplier)
                }
                override fun publishDevicePauseBatch(sessionIds: List<String>) =
                    statePublisher.publishResumePauseBatch(sessionIds)
                override fun publishAudioDeviceDisconnected(sessionIds: List<String>) =
                    statePublisher.publishAudioDeviceDisconnected(sessionIds)
                override fun cancelPendingPlaybackStartsForDeviceDisconnect(): List<String> =
                    queuePreparation.cancelPlaybackPreparations() +
                        restoreCoordinator.cancelPendingPlaybackStartsForDeviceDisconnect()
                override fun publishAllSessions() = statePublisher.publishAllSessionStates()
                override fun persistNow() = statePersistence.persistNow()
                override fun schedulePersist() = statePersistence.schedulePersist()
                override fun syncForeground() = syncForegroundState()
                override fun ensureProgressHeartbeat() = progressHeartbeat.ensure()
                override fun logInfo(message: String) = this@NativePlaybackService.logInfo(message)
            },
            audioFocus = audioFocusController
        )
    }
    private val audioDeviceDisconnectMonitor by lazy {
        NativePlaybackAudioDeviceDisconnectMonitor(
            context = applicationContext,
            onRouteChanged = ::enforcePlaybackOutput,
            onDisconnected = focusRecovery::onAudioDeviceDisconnected
        )
    }
    private val playbackRecovery: NativePlaybackRecoveryController by lazy {
        NativePlaybackRecoveryController(
            host = object : NativePlaybackRecoveryHost {
                override fun outputAllowed() = isPlaybackOutputAllowed()
                override val interruptionActive: Boolean
                    get() = focusRecovery.interruptionActive
                override fun session(sessionId: String) = sessionManager.get(sessionId)
                override fun requestAudioFocus() = focusRecovery.requestIfNeeded()
                override fun establishForegroundPlayback(sessionId: String): Boolean {
                    syncWakeLocks()
                    return foregroundCoordinator.startOrUpdate().playbackAllowed
                }
                override fun ensurePlayer(session: NativePlaybackSession) = ensureFocusedPlayer(session)
                override fun onBeforeReleasePlayer(session: NativePlaybackSession) {
                    detachPlayerAttachments(session, "playback_recovery_rebuild", keepSessionAlive = true)
                }
                override fun prepareRecoveryQueue(
                    sessionId: String,
                    queue: List<NativeMediaItemDescriptor>,
                    isCurrent: () -> Boolean,
                    complete: (Result<NativePlaybackQueue>) -> Unit
                ) = queuePreparation.prepare(
                    sessionId = sessionId,
                    queue = queue,
                    isCurrent = { controller() === this@NativePlaybackService && isCurrent() },
                    kind = NativePlaybackQueuePreparation.RequestKind.PLAYBACK_PREPARATION,
                    complete = complete
                )
                override fun onPlaybackRecoveryAbandoned(sessionId: String) {
                    // This track can no longer reach its end. Let the other timer targets finish.
                    timerExecution.generationFor(sessionId)?.let { removeTimerPlaybackTarget(sessionId, it) }
                }
                override fun onRecoveryTimedOut(sessionId: String) {
                    val session = sessionManager.get(sessionId) ?: return
                    session.playerOrNull()?.pause()
                    detachPlayerAttachments(session, "playback_recovery_timed_out")
                    session.releasePlayer()
                    updateMediaSessionPlayer()
                    statePublisher.publishSessionState(sessionId)
                    if (hasPlaybackToKeepAlive()) {
                        statePersistence.persistNow()
                    } else {
                        stopIdleServiceAfterRestore(
                            restoreCoordinator.latestStartId, "playback_recovery_timed_out", preserveVideo = false
                        )
                    }
                }
                override fun publishSession(sessionId: String) {
                    statePublisher.publishSessionState(sessionId)
                }
                override fun persistNow() = statePersistence.persistNow()
                override fun schedulePersist() = statePersistence.schedulePersist()
                override fun syncForeground() = syncForegroundState()
                override fun onNetworkRecoveryTriggered() {
                    NetworkRouteRuntime.get(applicationContext).evictIdleConnections()
                }
                override fun logInfo(message: String, session: NativePlaybackSession?) =
                    this@NativePlaybackService.logInfo(message, session)

                override fun logWarn(
                    message: String,
                    session: NativePlaybackSession?
                ) = this@NativePlaybackService.logWarn(message, session)
            },
            environment = AndroidNativePlaybackRecoveryEnvironment(
                context = this,
                handler = mainHandler,
                logWarn = { message, error -> logWarn(message, error = error) }
            ),
            isScreenInteractive = progressHeartbeat::isScreenInteractive
        )
    }
    private val wakeLocks by lazy {
        NativePlaybackWakeLockController(
            context = applicationContext ?: this,
            logInfo = ::logInfo,
            logWarn = { message, error -> logWarn(message, error = error) }
        )
    }
    private val foregroundCoordinator: NativePlaybackForegroundCoordinator by lazy {
        NativePlaybackForegroundCoordinator(
            host = notificationHost,
            environment = object : NativePlaybackForegroundEnvironment {
                override fun postDelayed(runnable: Runnable, delayMs: Long) {
                    mainHandler.postDelayed(runnable, delayMs)
                }

                override fun remove(runnable: Runnable) {
                    mainHandler.removeCallbacks(runnable)
                }
            },
            watchdogIntervalMs = FOREGROUND_WATCHDOG_INTERVAL_MS,
            idleGracePeriodMs = FOREGROUND_IDLE_GRACE_PERIOD_MS
        )
    }
    private var attemptedStickyPlaybackRestore = false
    private var playbackBehavior = StoredPlaybackBehavior()
    private var playbackBehaviorReady = false
    private var playbackBehaviorExplicitlySet = false
    override fun onCreate() {
        super.onCreate()
        NativePlaybackUsageLedger.get(this).preloadAsync()
        NativePlaybackMediaCache.prewarmAsync(applicationContext)
        val cachedBehavior = NativePlaybackStateStore.cachedPlaybackBehavior(applicationContext)
        if (cachedBehavior != null) {
            playbackBehavior = cachedBehavior
            playbackBehaviorReady = true
            NativePlaybackStateStore.preloadAsync(applicationContext)
        } else if (android.os.Build.FINGERPRINT == "robolectric") {
            playbackBehavior = NativePlaybackStateStore.loadPlaybackBehavior(applicationContext)
            playbackBehaviorReady = true
        } else {
            NativePlaybackStateStore.preloadAsync(applicationContext) { loaded ->
                mainHandler.post {
                    if (!playbackBehaviorExplicitlySet && instance === this) {
                        applyPlaybackBehavior(loaded, persist = false)
                    }
                }
            }
        }
        audioDeviceDisconnectMonitor.start()
        audioDeviceDisconnectMonitor.watchHeadphones(
            playbackBehavior.headphonesOnly || playbackBehavior.resumeOnHeadphoneReconnect
        )
        progressHeartbeat.start()
        videoOutputs.setScreenInteractive(progressHeartbeat.isScreenInteractive())
        notificationHost.initialize()
        instance = this
        publishController(this)
        logInfo("on_create")
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val startDecision = nativePlaybackStartDecision(
            intent = intent,
            expectedToken = internalStartToken,
            onUnreadableExtras = {
                logSecurityEvent("playback_service_start_extras_unreadable", null)
            }
        )
        if (!startDecision.accepted) {
            logSecurityEvent(
                "playback_service_start_rejected reason=${startDecision.rejectionReason}",
                null
            )
            return finishStartWithoutRestore(startId)
        }
        restoreCoordinator.acceptStart(startId)
        pendingIdleExit = null
        if (stoppingForIdleExit) {
            stoppingForIdleExit = false
            publishController(this)
        }
        super.onStartCommand(intent, flags, startId)
        if (startDecision.source == NativePlaybackStartSource.TRANSPORT) {
            intent?.data?.lastPathSegment?.let { sessionId ->
                notificationHost.handleTransport(checkNotNull(startDecision.transportCommand), sessionId)
            }
            return finishStartWithoutRestore(startId)
        }
        if (startDecision.requireForegroundBootstrap) {
            logInfo("on_start_command foreground_bootstrap_requested")
            foregroundCoordinator.startBootstrap()
        }
        if (startDecision.shouldAttemptRestore &&
            shouldAttemptStickyPlaybackRestore(sessionManager.isNotEmpty, attemptedStickyPlaybackRestore)
        ) {
            attemptedStickyPlaybackRestore = true
            restoreCoordinator.restoreAfterServiceRestart(startId)
        }
        return START_STICKY
    }

    internal val widgetState get() = notificationHost.widgetState

    internal fun updateWidgetCover(id: String, path: String, colors: Map<*, *>?) =
        notificationHost.updateWidgetCover(id, path, colors)

    private fun ensurePlaybackBehaviorReady() {
        if (playbackBehaviorReady || playbackBehaviorExplicitlySet) return
        applyPlaybackBehavior(
            NativePlaybackStateStore.loadPlaybackBehavior(applicationContext),
            persist = false
        )
    }

    private fun applyPlaybackBehavior(next: StoredPlaybackBehavior, persist: Boolean) {
        val privacyChanged = next.privatePlayback != playbackBehavior.privatePlayback
        playbackBehavior = next
        playbackBehaviorReady = true
        if (persist) NativePlaybackStateStore.savePlaybackBehaviorAsync(applicationContext, next)
        if (!next.resumeOnHeadphoneReconnect) {
            focusRecovery.clearDisconnectPendingResume()
            cancelDisconnectWindowIdleExit()
        }
        audioDeviceDisconnectMonitor.watchHeadphones(
            next.headphonesOnly || next.resumeOnHeadphoneReconnect
        )
        enforcePlaybackOutput()
        if (!privacyChanged) return
        mediaSessionHost.refreshPrivacy(notificationHost.pausedSession)
        foregroundCoordinator.sync()
        notificationHost.syncWidgetForDesktop()
        notifyQuickSettingsListeners()
        PlaybackQuickSettingsTileService.requestSync(applicationContext)
    }

    internal fun updatePlaybackSubtitle(sessionId: String, path: String, text: String?): Map<String, Any?> {
        if (notificationHost.updatePlaybackSubtitle(sessionId, path, text)) {
            val interactive = progressHeartbeat.isScreenInteractive()
            if (foregroundCoordinator.isStarted) {
                mediaSessionHost.refreshMetadataForPlayer(sessionManager.get(sessionId)?.playerOrNull())
                notificationHost.updateActiveSubtitleNotification(interactive)
            } else notificationHost.updatePausedSubtitleNotification(interactive)
        }
        return okResult(null)
    }

    private fun pauseFromMediaControls(sessionId: String) {
        @Suppress("UNCHECKED_CAST")
        val snapshot = pause(sessionId)["value"] as? Map<String, Any?>
        if (snapshot != null) statePublisher.publishResumePauseBatchSnapshots(listOf(snapshot))
    }

    private fun handleNotificationDismiss() {
        if (hasPlaybackToKeepAlive()) return
        foregroundCoordinator.stop(reason = "notification_dismissed")
        stopIdleServiceAfterRestore(
            startId = restoreCoordinator.latestStartId,
            reason = "notification_dismissed",
            preserveVideo = statePublisher.hasListeners
        )
    }

    private fun skipNotificationSession(session: NativePlaybackSession, forward: Boolean) {
        val canSkip = if (forward) session.hasNextMediaItem() else session.hasPreviousMediaItem()
        if (!canSkip) return
        clearTrackStopForManualCommand(session.sessionId)
        val player = session.playerOrNull()
        if (player != null) {
            if (forward) player.seekToNextMediaItem() else player.seekToPreviousMediaItem()
        } else if (session.stepQueueWithoutPlayer(forward)) {
            statePersistence.persistNow()
            statePublisher.publishSessionState(session.sessionId, includePositionChange = true)
        }
        if (notificationHost.pausedSession?.sessionId == session.sessionId) {
            notificationHost.updatePausedSession(session)
            foregroundCoordinator.refreshPausedNotification()
        } else if (!foregroundCoordinator.isStarted) {
            notificationHost.refreshIdleWidget(session)
        }
    }

    private fun onNotificationArtworkLoaded(artUri: String) {
        if (hasPlaybackToKeepAlive() && foregroundSession()?.artUri?.trim() == artUri) {
            foregroundCoordinator.startOrUpdate()
        } else if (notificationHost.pausedSession?.artUri?.trim() == artUri) {
            foregroundCoordinator.refreshPausedNotification()
        } else {
            notificationHost.refreshWidgetArtwork(artUri)
        }
    }

    private fun finishStartWithoutRestore(startId: Int): Int {
        if (sessionManager.isNotEmpty || hasPlaybackToKeepAlive() || foregroundCoordinator.isStarted) {
            return START_STICKY
        }
        if (notificationHost.pausedSession == null) stopSelfResult(startId)
        return START_NOT_STICKY
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? =
        mediaSessionHost.ensure()

    override fun onUpdateNotification(session: MediaSession, startInForeground: Boolean) {
        // Foreground state and notifications are owned by the dedicated
        // coordinator. Letting Media3 publish here can call stopForeground()
        // and suspend screen-off playback under Doze.
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        if (hasPlaybackToKeepAlive()) {
            foregroundCoordinator.sync()
            foregroundCoordinator.repairNotificationIfMissing()
        } else {
            notificationHost.pausedSession = null
            stopIdleServiceAfterRestore(restoreCoordinator.latestStartId, "task_removed_no_playback", preserveVideo = false)
        }
    }

    override fun onDestroy() {
        pendingIdleExit = null
        cancelDisconnectWindowIdleExit()
        usage.finish()
        logInfo(
            "on_destroy_begin sessions=${sessionManager.size} " +
                "foregroundStarted=${foregroundCoordinator.isStarted}"
        )
        var firstFailure = runPlaybackShutdownActions(
            listOf(
                statePublisher::shutdown,
                videoOutputs::clear,
                restoreCoordinator::shutdown,
                audioDeviceDisconnectMonitor::shutdown,
                progressHeartbeat::shutdown,
                queuePreparation::shutdown,
                statePersistence::shutdown,
                playbackRecovery::clearAll,
                { mediaSessionHost.release("on_destroy") },
                retiredVideoSessions::releaseAll,
                {
                    runPlaybackShutdownActions(sessionManager.releaseAll())
                        ?.let { throw it }
                },
                sessionManager::clear,
                { notificationHost.pausedSession = null },
                notificationHost.artworkLoader::shutdown,
                foregroundCoordinator::shutdown,
                { wakeLocks.releaseAll("on_destroy") },
                { focusRecovery.abandon(reason = "on_destroy") },
                timerResumeFade::cancel,
                timerExecution::cancel,
                {
                    if (instance === this) {
                        instance = null
                        publishController(null)
                    }
                    PlaybackQuickSettingsTileService.requestSync(applicationContext)
                }
            )
        )
        try {
            super.onDestroy()
        } catch (error: Throwable) {
            if (firstFailure == null) firstFailure = error
        }
        firstFailure?.let { error ->
            logWarn("on_destroy_failed error=${error.javaClass.simpleName}", error = error)
        }
        logInfo("on_destroy_end")
    }

    internal fun hasSession(sessionId: String): Boolean = sessionManager.contains(sessionId)

    fun addStateListener(ownerId: String, listener: (Map<String, Any?>) -> Unit) {
        statePublisher.addListener(ownerId, listener)
        notificationHost.syncSubtitleTarget()
        progressHeartbeat.ensure()
    }

    fun removeStateListener(ownerId: String) {
        statePublisher.removeListener(ownerId)
        progressHeartbeat.stopIfUnobserved()
        if (!statePublisher.hasListeners) syncForegroundState()
    }

    internal fun registerVideoOutput(
        sessionId: String,
        ownerId: String,
        output: NativeVideoOutputBinding<Player>
    ) = videoOutputs.register(sessionId, ownerId, output)

    private val videoHost = PlaybackVideoOutputHost(videoOutputs, ::addStateListener, ::removeStateListener)

    internal fun unregisterVideoOutput(sessionId: String, ownerId: String) {
        videoOutputs.unregister(sessionId, ownerId)
    }

    internal fun settleForegroundAfterBridgeAttach() {
        syncForegroundState()
        foregroundCoordinator.repairNotificationIfMissing()
    }

    internal fun prepareSession(args: NativePrepareSessionArguments): Map<String, Any?> {
        ensurePlaybackBehaviorReady()
        if (args.autoPlay && !isPlaybackOutputAllowed()) return rejectSpeakerPlayback(args.sessionId)
        val sessionId = args.sessionId
        val nativeSession = if (args.reuseExistingQueue) {
            sessionManager.reusableSessionFor(sessionId, args.queueStartIndex, args.uri, args.explicitPath)
                ?: return channelFailure(
                    code = ChannelErrorCodes.QUEUE_RESYNC_REQUIRED,
                    message = "Existing playback queue cannot be reused."
                )
        } else {
            sessionManager.getOrCreate(sessionId)
        }
        if (args.reuseExistingQueue) {
            playbackRecovery.resetHealth(sessionId, "prepare_session", cancelRecovery = true)
            queuePreparation.cancel(sessionId)
        }
        if (nativeSession.path != null && (nativeSession.path != args.path || nativeSession.queueIndex != args.queueStartIndex)) {
            clearTrackStopForManualCommand(sessionId)
        }
        focusRecovery.removePending(sessionId)
        return try {
            timerResumeFade.remove(sessionId, restore = true)
            if (args.reuseExistingQueue) {
                nativeSession.jumpInExistingQueue(args)
            } else {
                nativeSession.configure(args.copy(deferPlayerCreation = !args.autoPlay))
            }
            notificationHost.registerSessionArtworkHeaders(nativeSession)
            if (args.autoPlay) {
                notificationHost.pausedSession = null
                removeTimerPlaybackTarget(sessionId)
                playbackSuspended = false
                focusSession(sessionId)
                markPlaybackIntended(sessionId)
                val player = ensureFocusedPlayer(nativeSession)
                explicitPlaybackError(sessionId)?.let { return errorResult(it) }
                player.play()
            } else {
                clearPlaybackIntent(sessionId)
                if (!args.deferPlayerCreation) foregroundCoordinator.holdPlaybackStart(sessionId)
            }
            evictPlayersIfNeeded()
            val snapshot = statePublisher.publishSessionState(sessionId, includePositionChange = true)
                ?: nativeSession.snapshot()
            progressHeartbeat.ensure()
            statePersistence.persistNow()
            statePersistence.ensureTicker()
            syncForegroundState()
            if (!args.autoPlay) notificationHost.syncWidgetForDesktop()
            okResult(snapshot)
        } catch (e: Exception) {
            if (args.reuseExistingQueue) {
                return errorResult("Failed to reuse session queue: ${e.message}")
            }
            val wasFocused = focusedSessionId == sessionId
            sessionManager.remove(sessionId)
            nativeSession.release()
            usage.update()
            clearPlaybackIntent(sessionId)
            if (wasFocused) updateMediaSessionPlayer()
            syncForegroundState()
            errorResult("Failed to prepare session: ${e.message}")
        }
    }

    internal val commandPreparation by lazy {
        NativePlaybackCommandPreparation(this, sessionManager, queuePreparation, playbackRecovery, restoreCoordinator)
    }
    internal fun updateQueue(
        args: NativeUpdateQueueArguments,
        prepared: NativePlaybackQueue? = null
    ): Map<String, Any?> {
        val session = sessionManager.get(args.sessionId) ?: return errorResult("Unknown session.")
        if (args.queueRevision < session.queueRevision) return okResult(session.snapshot())
        session.queueRevision = args.queueRevision
        if (args.queue.isEmpty()) {
            queuePreparation.cancel(args.sessionId)
            clearPlaybackIntent(args.sessionId)
            detachPlayerAttachments(session, "clear_queue")
            session.clearQueue()
            updateMediaSessionPlayer()
        } else {
            session.updateQueue(args.queue, args.queueStartIndex, args.repeatOne,
                args.repeatAll, args.shuffle, prepared)
        }
        val snapshot = statePublisher.publishSessionState(args.sessionId, includePositionChange = true)
        statePersistence.persistNow()
        syncForegroundState()
        return okResult(snapshot)
    }

    fun updateArtwork(
        sessionId: String,
        path: String,
        artUri: String?
    ): Map<String, Any?> {
        val normalized = artUri?.trim()?.takeIf(String::isNotEmpty)
        var changed = false
        sessionManager.get(sessionId)?.let { session ->
            if (session.updateArtwork(path, normalized)) {
                changed = true
                notificationHost.registerSessionArtworkHeaders(session, normalized)
                mediaSessionHost.refreshMetadataForPlayer(session.playerOrNull())
                statePersistence.schedulePersist()
                if (normalized != null) {
                    notificationHost.artworkLoader.requestIfNeeded(normalized)
                }
                if (hasPlaybackToKeepAlive()) {
                    foregroundCoordinator.startOrUpdate()
                } else if (notificationHost.pausedSession == null) {
                    notificationHost.refreshIdleWidget(session)
                }
            }
        }
        if (notificationHost.updatePausedArtwork(sessionId, path, normalized)) {
            foregroundCoordinator.refreshPausedNotification()
            changed = true
        }
        if (changed && normalized != null && notificationHost.artworkLoader.peekCached(normalized) != null) {
            onNotificationArtworkLoaded(normalized)
        }
        return okResult(null)
    }

    fun play(
        sessionId: String,
        transportCommandId: Long = 0L,
        exclusive: Boolean = false,
        initialFade: Float = 1f
    ): Map<String, Any?> {
        ensurePlaybackBehaviorReady()
        if (!isPlaybackOutputAllowed()) return rejectSpeakerPlayback(sessionId)
        val session = sessionManager.get(sessionId) ?: run {
            syncForegroundState()
            return errorResult("Unknown session.")
        }
        if (session.stoppedAtTrackBoundary) {
            clearTrackStopForManualCommand(sessionId)
        } else {
            removeTimerPlaybackTarget(sessionId)
        }
        val pausedSessionIds = if (exclusive) {
            exclusivePlaybackSessionIdsToPause(
                targetSessionId = sessionId,
                sessionPlaybackIntent = sessionManager.playbackIntentBySessionId(playbackRecovery::isIntended)
            )
        } else emptyList()
        if (transportCommandId > 0L) {
            session.transportCommandId = transportCommandId
        }
        focusRecovery.removePending(sessionId)
        playbackSuspended = false
        val playerBeforePlay = session.playerOrNull()
        val needsImmediateRecovery = playerBeforePlay != null &&
            playerBeforePlay.playerError != null
        markPlaybackIntended(sessionId)
        timerResumeFade.remove(sessionId)
        cancelSoftFade(sessionId)
        session.applyPlayMultipliers(initialFade, playbackBehavior.softTransitionFade, needsImmediateRecovery)
        focusSession(sessionId)
        explicitPlaybackError(sessionId)?.let { return errorResult(it) }
        notificationHost.pausedSession = null
        pausedSessionIds.forEach { pausedSessionId ->
            clearTrackStopForManualCommand(pausedSessionId)
            val pausedSession = sessionManager.get(pausedSessionId) ?: return@forEach
            if (transportCommandId > 0L) {
                pausedSession.transportCommandId = transportCommandId
            }
            focusRecovery.removePending(pausedSessionId)
            clearPlaybackIntent(pausedSessionId)
            pausedSession.playerOrNull()?.pause()
            timerResumeFade.remove(pausedSessionId, restore = true)
        }
        if (needsImmediateRecovery) {
            playbackRecovery.retryNow(sessionId, "user_retry")
        } else {
            ensureFocusedPlayer(session).play()
            if (playbackBehavior.softTransitionFade) {
                startSoftFadeIn(sessionId)
            }
        }
        if (transportCommandId == 0L) {
            PlaybackTimerAlarmScheduler.startWaitingTriggerTimerIfNeeded(
                applicationContext,
                sessionId
            )
        }
        evictPlayersIfNeeded()
        pausedSessionIds.forEach { statePublisher.publishSessionState(it, includePositionChange = true) }
        val snapshot = statePublisher.publishSessionState(sessionId, includePositionChange = true)
        progressHeartbeat.ensure()
        statePersistence.schedulePersist()
        statePersistence.ensureTicker()
        syncForegroundState()
        return okResult(snapshot)
    }

    private fun explicitPlaybackError(sessionId: String): String? {
        val ids = listOf(sessionId)
        if (!establishForegroundPlaybackOrRollback(ids)) return FOREGROUND_PLAYBACK_UNAVAILABLE_ERROR
        if (focusRecovery.requestForExplicitPlayback()) return null
        rollbackPlaybackStart(ids, "audio_focus_denied")
        return "Audio focus was denied."
    }

    fun pause(
        sessionId: String,
        transportCommandId: Long = 0L
    ): Map<String, Any?> = pauseInternal(
        sessionId = sessionId,
        transportCommandId = transportCommandId,
        clearManualTimerTargets = true
    )

    private fun pauseInternal(
        sessionId: String,
        transportCommandId: Long = 0L,
        clearManualTimerTargets: Boolean = true,
        retainPausedNotification: Boolean = true
    ): Map<String, Any?> {
        if (clearManualTimerTargets) {
            clearTrackStopForManualCommand(sessionId)
        }
        queuePreparation.cancel(sessionId)
        restoreCoordinator.excludeSessionFromRestartRestore(sessionId)
        timerResumeFade.remove(sessionId, restore = true)
        cancelSoftFade(sessionId)
        val session = sessionManager.get(sessionId) ?: return okResult(null)
        if (transportCommandId > 0L) session.transportCommandId = transportCommandId
        val wasActiveOrNotified = retainPausedNotification && (
            foregroundCoordinator.isStarted ||
                notificationHost.pausedSession?.sessionId == sessionId
            )
        if (!retainPausedNotification && notificationHost.pausedSession?.sessionId == sessionId) {
            notificationHost.pausedSession = null
        }
        focusRecovery.removePending(sessionId)
        clearPlaybackIntent(sessionId)
        val livePlayer = session.playerOrNull()
        if (playbackBehavior.softTransitionFade && livePlayer != null && livePlayer.isPlaying) {
            startSoftFadeOutAndPause(sessionId, session, wasActiveOrNotified)
            return okResult(session.snapshot())
        }
        session.applySoftTransitionMultiplier(1f)
        livePlayer?.pause()
        if (wasActiveOrNotified) {
            notificationHost.capturePausedNotificationIfIdle(session)
        }
        return finishRetirement(retirePausedSession(session, allowWarmAudioRetention = true))
    }

    fun stop(sessionId: String): Map<String, Any?> {
        clearTrackStopForManualCommand(sessionId)
        queuePreparation.cancel(sessionId)
        restoreCoordinator.excludeSessionFromRestartRestore(sessionId)
        timerResumeFade.remove(sessionId, restore = true)
        val session = sessionManager.get(sessionId) ?: return errorResult("Unknown session.")
        if (notificationHost.pausedSession?.sessionId == sessionId) {
            notificationHost.pausedSession = null
        }
        focusRecovery.removePending(sessionId)
        clearPlaybackIntent(sessionId)
        val player = session.playerOrNull()
        player?.stop()
        player?.clearMediaItems()
        return finishRetirement(retireSession(session, "idle"))
    }

    private fun finishRetirement(snapshot: Map<String, Any?>): Map<String, Any?> {
        evictPlayersIfNeeded()
        statePersistence.persistNow()
        syncForegroundState()
        return okResult(snapshot)
    }

    fun seek(sessionId: String, positionMs: Long): Map<String, Any?> {
        val session = sessionManager.get(sessionId) ?: return errorResult("Unknown session.")
        playbackRecovery.seek(session, positionMs)
        return publishAndPersist(sessionId, includePositionChange = true)
    }

    private fun publishAndPersist(
        sessionId: String,
        includePositionChange: Boolean = false
    ): Map<String, Any?> {
        val snapshot = statePublisher.publishSessionState(sessionId, includePositionChange = includePositionChange)
        statePersistence.schedulePersist()
        return okResult(snapshot)
    }

    fun setVolume(sessionId: String, volume: Float): Map<String, Any?> {
        val session = sessionManager.get(sessionId) ?: return errorResult("Unknown session.")
        session.applyVolume(volume)
        return publishAndPersist(sessionId)
    }

    fun setFadeMultiplier(sessionId: String, multiplier: Float): Map<String, Any?> {
        timerResumeFade.remove(sessionId)
        val session = sessionManager.get(sessionId) ?: return errorResult("Unknown session.")
        session.applyFadeMultiplier(multiplier)
        return okResult(session.snapshot())
    }

    fun setStopAfterCurrentTrack(sessionId: String, enabled: Boolean): Map<String, Any?> {
        val session = sessionManager.get(sessionId) ?: return errorResult("Unknown session.")
        session.stopAfterCurrentTrack = enabled
        session.stoppedAtTrackBoundary = false
        session.syncPauseAtTrackEnd()
        return okResult(statePublisher.publishSessionState(sessionId))
    }

    private fun removeTimerPlaybackTarget(sessionId: String, expectedGeneration: Int? = null) {
        val armedGeneration = expectedGeneration ?: timerExecution.generationFor(sessionId)
        val finishedAllTargets = timerExecution.removeTargetWithoutCallback(sessionId)
        PlaybackTimerAlarmScheduler.removePlaybackTargetAsync(
            context = this,
            sessionId = sessionId,
            expectedGeneration = expectedGeneration,
            completeTrackStopGeneration = armedGeneration.takeIf { finishedAllTargets }
        )
    }

    private fun clearTrackStopForManualCommand(sessionId: String) {
        // Update recovery IDs before settling the last target, which may schedule resume.
        sessionManager.get(sessionId)?.let {
            it.stopAfterCurrentTrack = false
            it.stoppedAtTrackBoundary = false
            it.syncPauseAtTrackEnd()
        }
        removeTimerPlaybackTarget(sessionId)
    }

    fun setSpeed(sessionId: String, speed: Float): Map<String, Any?> {
        val session = sessionManager.get(sessionId) ?: return errorResult("Unknown session.")
        session.applySpeed(speed)
        return publishAndPersist(sessionId)
    }

    fun setTemporarySpeed(sessionId: String, speed: Float?): Map<String, Any?> {
        val session = sessionManager.get(sessionId) ?: return errorResult("Unknown session.")
        session.applyTemporarySpeed(speed)
        return okResult(statePublisher.publishSessionState(sessionId))
    }

    fun clearTemporarySpeeds() {
        sessionManager.forEach { session ->
            session.applyTemporarySpeed(null)
            session.refreshProgressAnchor()
        }
    }

    internal fun setAudioEffects(sessionId: String, effects: NativeAudioEffects): Map<String, Any?> {
        val session = sessionManager.get(sessionId) ?: return errorResult("Unknown session.")
        session.applyAudioEffects(effects)
        val snapshot = statePublisher.publishSessionState(sessionId)
        statePersistence.schedulePersist()
        syncForegroundState()
        return okResult(snapshot)
    }

    internal fun setAbLoop(sessionId: String, startMs: Long?, endMs: Long?): Map<String, Any?> {
        val session = sessionManager.get(sessionId) ?: return okResult(false)
        val supported = session.setAbLoop(startMs, endMs)
        return okResult(supported)
    }

    private val softFadeRunnables = HashMap<String, Runnable>()
    private val softFadeGenerations = HashMap<String, Int>()

    private fun cancelSoftFade(sessionId: String) {
        softFadeGenerations[sessionId] = (softFadeGenerations[sessionId] ?: 0) + 1
        softFadeRunnables.remove(sessionId)?.let { mainHandler.removeCallbacks(it) }
    }

    private fun startSoftFadeIn(sessionId: String) {
        cancelSoftFade(sessionId)
        val gen = softFadeGenerations[sessionId] ?: 0
        val totalSteps = 6
        val stepDelayMs = 30L
        var step = 1
        lateinit var runnable: Runnable
        runnable = Runnable {
            if (softFadeGenerations[sessionId] != gen) return@Runnable
            val session = sessionManager.get(sessionId)
            if (session == null || !playbackRecovery.isIntended(sessionId)) {
                softFadeRunnables.remove(sessionId)
                return@Runnable
            }
            val fraction = (step.toFloat() / totalSteps.toFloat()).coerceIn(0f, 1f)
            val multiplier = 0.15f + 0.85f * fraction * fraction
            session.applySoftTransitionMultiplier(multiplier)
            if (step < totalSteps) {
                step++
                mainHandler.postDelayed(runnable, stepDelayMs)
            } else {
                softFadeRunnables.remove(sessionId)
            }
        }
        softFadeRunnables[sessionId] = runnable
        mainHandler.postDelayed(runnable, stepDelayMs)
    }

    private fun startSoftFadeOutAndPause(
        sessionId: String,
        session: NativePlaybackSession,
        wasActiveOrNotified: Boolean
    ) {
        cancelSoftFade(sessionId)
        val gen = softFadeGenerations[sessionId] ?: 0
        val totalSteps = 6
        val stepDelayMs = 28L
        var step = 1
        lateinit var runnable: Runnable
        runnable = Runnable {
            if (softFadeGenerations[sessionId] != gen) return@Runnable
            val liveSession = sessionManager.get(sessionId)
            if (liveSession !== session || playbackRecovery.isIntended(sessionId)) {
                softFadeRunnables.remove(sessionId)
                return@Runnable
            }
            val remaining = (1f - step.toFloat() / totalSteps.toFloat()).coerceIn(0f, 1f)
            liveSession.applySoftTransitionMultiplier(remaining * remaining)
            if (step < totalSteps) {
                step++
                mainHandler.postDelayed(runnable, stepDelayMs)
            } else {
                softFadeRunnables.remove(sessionId)
                liveSession.playerOrNull()?.pause()
                liveSession.applySoftTransitionMultiplier(1f)
                if (wasActiveOrNotified) {
                    notificationHost.capturePausedNotificationIfIdle(liveSession)
                }
                finishRetirement(retirePausedSession(liveSession, allowWarmAudioRetention = true))
            }
        }
        softFadeRunnables[sessionId] = runnable
        mainHandler.postDelayed(runnable, stepDelayMs)
    }

    internal fun setRepeatOne(args: NativeRepeatOneArguments): Map<String, Any?> {
        val session = sessionManager.get(args.sessionId) ?: return errorResult("Unknown session.")
        session.setRepeatOne(args)
        statePersistence.schedulePersist()
        return okResult(session.snapshot())
    }

    fun removeSession(sessionId: String): Map<String, Any?> {
        timerResumeFade.remove(sessionId)
        clearTrackStopForManualCommand(sessionId)
        queuePreparation.cancel(sessionId)
        restoreCoordinator.excludeSessionFromRestartRestore(sessionId)
        focusRecovery.removePending(sessionId)
        clearPlaybackIntent(sessionId)
        if (notificationHost.pausedSession?.sessionId == sessionId) {
            notificationHost.pausedSession = null
        }
        val wasFocused = focusedSessionId == sessionId
        val player = sessionManager.get(sessionId)?.playerOrNull()
        val wasAttached = mediaSessionHost.isAttachedTo(player)
        if (wasAttached) mediaSessionHost.parkIfAttached(player, "remove_session")
        val deferRelease = player != null && videoOutputs.hasOutput(sessionId)
        if (!deferRelease) videoOutputs.detachPlayer(sessionId)
        usage.update()
        sessionManager.remove(sessionId)?.let { session ->
            if (deferRelease) retiredVideoSessions.deferRelease(session) else session.release()
        }
        usage.update()
        statePersistence.removeSession(sessionId)
        if (wasFocused || wasAttached) {
            updateMediaSessionPlayer()
        }
        if (sessionManager.isEmpty) {
            usage.stop()
            statePersistence.stopTicker()
            statePersistence.cancelScheduledPersist()
            mediaSessionHost.release("remove_session_empty")
            focusRecovery.abandon(reason = "remove_session_empty")
            foregroundCoordinator.stop(reason = "remove_session_empty")
            stopServiceForIdleExit("remove_session_empty")
        } else {
            statePersistence.persistNow()
            syncForegroundState()
        }
        return okResult(null)
    }

    fun pauseAll(): Map<String, Any?> {
        val hadActiveOrNotified = foregroundCoordinator.isStarted ||
            notificationHost.pausedSession != null
        val pausedCandidate = if (hadActiveOrNotified) {
            notificationHost.pausedCandidate()
        } else {
            null
        }
        timerResumeFade.cancel()
        queuePreparation.cancelAll()
        restoreCoordinator.cancelRestartRestore()
        focusRecovery.clearInterruptionState()
        playbackRecovery.clearAll()
        playbackSuspended = true
        notificationHost.pausedSession = pausedCandidate
        sessionManager.allSessions.forEach {
            clearTrackStopForManualCommand(it.sessionId)
            foregroundCoordinator.settlePlaybackStart(it.sessionId)
            it.playerOrNull()?.pause()
            retirePausedSession(it)
        }
        evictPlayersIfNeeded()
        statePublisher.publishAllSessionStates()
        statePersistence.persistNow()
        usage.stop()
        focusRecovery.abandon(reason = "pause_all")
        if (pausedCandidate != null) {
            notificationHost.attachPaused(pausedCandidate)
            foregroundCoordinator.demoteToPaused(reason = "pause_all")
        } else {
            foregroundCoordinator.stop(reason = "pause_all")
        }
        return okResult(null)
    }

    fun clearAll(): Map<String, Any?> {
        timerResumeFade.cancel()
        queuePreparation.cancelAll()
        restoreCoordinator.cancelRestartRestore()
        focusRecovery.clearInterruptionState()
        playbackRecovery.clearAll()
        notificationHost.pausedSession = null
        videoOutputs.clear()
        sessionManager.forEach { it.release() }
        sessionManager.clear()
        usage.update()
        usage.stop()
        mediaSessionHost.release("clear_all")
        statePersistence.stopTicker()
        statePersistence.cancelScheduledPersist()
        statePersistence.clearSessions()
        PlaybackTimerAlarmScheduler.clearAllAsync(applicationContext)
        focusRecovery.abandon(reason = "clear_all")
        foregroundCoordinator.stop(reason = "clear_all")
        stopServiceForIdleExit("clear_all")
        return okResult(null)
    }

    fun snapshot(): Map<String, Any?> {
        val response = okResult(sessionManager.snapshot())
        syncForegroundState()
        return response
    }

    private fun isPlaybackOutputAllowed() =
        !playbackBehavior.headphonesOnly || audioDeviceDisconnectMonitor.hasHeadphoneRoute()

    internal fun quickSettingsTileSnapshot(): QuickSettingsTileSnapshot {
        val active = foregroundSession()
        val paused = notificationHost.pausedSession
        val session = active ?: paused?.sessionId?.let(sessionManager::get)
        val isPlaying = active != null && (
            playbackRecovery.isIntended(active.sessionId) ||
                active.playerOrNull()?.let { it.isPlaying || it.playWhenReady } == true
            )
        val title = active?.title ?: paused?.title ?: session?.title
        val hasSession = active != null || paused != null || session != null
        return QuickSettingsTileSnapshot(
            hasSession = hasSession,
            isPlaying = isPlaying,
            title = title,
            privatePlayback = playbackBehavior.privatePlayback
        )
    }

    internal fun togglePrimaryFromQuickSettings(): Boolean {
        val active = foregroundSession()
        val paused = notificationHost.pausedSession
        val targetId = active?.sessionId ?: paused?.sessionId ?: return false
        val isPlaying = active != null && (
            playbackRecovery.isIntended(active.sessionId) ||
                active.playerOrNull()?.let { it.isPlaying || it.playWhenReady } == true
            )
        val command = if (isPlaying) NATIVE_PLAYBACK_TRANSPORT_PAUSE else NATIVE_PLAYBACK_TRANSPORT_PLAY
        notificationHost.handleTransport(command, targetId)
        PlaybackQuickSettingsTileService.requestSync(applicationContext)
        return true
    }

    private fun enforcePlaybackOutput() {
        if (playbackBehavior.headphonesOnly &&
            (hasActivePlayback() || focusRecovery.hasPendingResume() || playbackRecovery.intendedSessionIds.isNotEmpty()) &&
            !isPlaybackOutputAllowed()
        ) {
            focusRecovery.onAudioDeviceDisconnected()
            return
        }
        if (playbackBehavior.resumeOnHeadphoneReconnect &&
            audioDeviceDisconnectMonitor.hasHeadphoneRoute()
        ) {
            focusRecovery.onHeadphoneRouteConnected()
        }
    }

    private fun rejectSpeakerPlayback(sessionId: String): Map<String, Any?> {
        foregroundCoordinator.settlePlaybackStart(sessionId)
        focusRecovery.onAudioDeviceDisconnected()
        return errorResult("headphones_required")
    }

    fun setPlaybackBehavior(
        privatePlayback: Boolean, pauseOnAudioDeviceDisconnect: Boolean, requestAudioFocus: Boolean,
        pauseOnTransientAudioFocusLoss: Boolean, resumeAfterTransientAudioFocusGain: Boolean,
        headphonesOnly: Boolean, softTransitionFade: Boolean = false,
        resumeOnHeadphoneReconnect: Boolean = false
    ): Map<String, Any?> {
        val previouslyRequestedAudioFocus = playbackBehavior.requestAudioFocus
        playbackBehaviorExplicitlySet = true
        applyPlaybackBehavior(
            StoredPlaybackBehavior(
                privatePlayback = privatePlayback, headphonesOnly = headphonesOnly,
                pauseOnAudioDeviceDisconnect = pauseOnAudioDeviceDisconnect, requestAudioFocus = requestAudioFocus,
                pauseOnTransientAudioFocusLoss = pauseOnTransientAudioFocusLoss,
                resumeAfterTransientAudioFocusGain = resumeAfterTransientAudioFocusGain,
                softTransitionFade = softTransitionFade,
                resumeOnHeadphoneReconnect = resumeOnHeadphoneReconnect
            ),
            persist = true
        )
        if (!requestAudioFocus) {
            focusRecovery.abandon(reason = "mix_with_others_enabled")
            statePublisher.publishAllSessionStates()
            statePersistence.schedulePersist()
        } else if (!previouslyRequestedAudioFocus && hasActivePlayback() && !focusRecovery.requestIfNeeded()) {
            logInfo("audio_focus_policy_restore_denied")
            focusRecovery.onFocusChange(AudioManager.AUDIOFOCUS_LOSS)
        }
        return okResult(null)
    }

    internal fun pausePlayingSessionsForTimer(generation: Int, stopAfterCurrentTrack: Boolean): NativeTimerPauseResult {
        val activeSessionIds = sessionManager.activePlaybackSessionIds()
        val interruptedSessionIds = focusRecovery.takePendingResumeSessions()
        val sessionIds = (activeSessionIds + interruptedSessionIds + playbackRecovery.intendedSessionIds).distinct()
        val trackEndTargets = if (stopAfterCurrentTrack) {
            activeSessionIds - interruptedSessionIds.toSet()
        } else {
            emptyList()
        }
        val immediatePauseTargets = if (stopAfterCurrentTrack) {
            sessionIds - trackEndTargets.toSet()
        } else {
            sessionIds
        }
        sessionIds.forEach(::clearPlaybackIntent)
        immediatePauseTargets.forEach {
            pauseInternal(
                it,
                clearManualTimerTargets = false,
                retainPausedNotification = false
            )
        }
        if (trackEndTargets.isNotEmpty()) timerExecution.arm(trackEndTargets, generation)
        if (sessionIds.isNotEmpty()) {
            statePublisher.publishAllSessionStates()
            statePersistence.persistNow()
        }
        syncForegroundState()
        return NativeTimerPauseResult(sessionIds, waitingForTrackEnd = trackEndTargets.isNotEmpty())
    }

    private fun resumeAfterServiceRestart(sessionId: String) {
        if (!isPlaybackOutputAllowed()) return
        val session = sessionManager.get(sessionId) ?: return
        if (sessionId in NativePlaybackStateStore.loadPausedSessionIds(this)) return
        val timer = NativePlaybackStateStore.loadTimerRuntimeState(this)
        val timerDue = timer?.timerEndsElapsedRealtimeMs?.let { it <= SystemClock.elapsedRealtime() }
            ?: (timer?.timerEndsAtWallClockMs?.let { it <= System.currentTimeMillis() } == true)
        if (timerDue) return

        focusSession(sessionId)
        notificationHost.pausedSession = null
        markPlaybackIntended(sessionId)
        val player = try {
            ensureFocusedPlayer(session)
        } catch (error: Exception) {
            logWarn("sticky_restore_play_failed error=${error.javaClass.simpleName}", session)
            rollbackPlaybackStart(listOf(sessionId), "sticky_restore_play_failed")
            return
        }
        if (!establishForegroundPlaybackOrRollback(listOf(sessionId))) return
        if (!focusRecovery.requestIfNeeded()) {
            rollbackPlaybackStart(listOf(sessionId), "sticky_restore_audio_focus_denied")
            return
        }
        try {
            player.play()
        } catch (error: Exception) {
            logWarn("sticky_restore_play_failed error=${error.javaClass.simpleName}", session)
            rollbackPlaybackStart(listOf(sessionId), "sticky_restore_play_failed")
        }
    }

    fun cancelTimerStopAfterCurrentTrack() = timerExecution.cancel()

    internal fun resumeSessionsForTimer(sessionIds: List<String>): NativeTimerResumeResult {
        ensurePlaybackBehaviorReady()
        if (sessionIds.isEmpty() || !isPlaybackOutputAllowed()) {
            return NativeTimerResumeResult(emptyList(), audioFocusDenied = false)
        }
        playbackSuspended = false
        notificationHost.pausedSession = null
        val resumableSessions = sessionIds.mapNotNull { sessionId ->
            focusRecovery.removePending(sessionId)
            sessionManager.get(sessionId)?.also { session ->
                markPlaybackIntended(sessionId)
                session.applyFadeMultiplier(0f)
                focusSession(sessionId)
                ensureFocusedPlayer(session)
            }
        }
        val resumableSessionIds = resumableSessions.map(NativePlaybackSession::sessionId)
        if (resumableSessions.isNotEmpty() && !establishForegroundPlaybackOrRollback(resumableSessionIds)) {
            return NativeTimerResumeResult(emptyList(), audioFocusDenied = true)
        }
        if (resumableSessions.isNotEmpty() && !focusRecovery.requestIfNeeded()) {
            rollbackPlaybackStart(resumableSessionIds, "timer_audio_focus_denied")
            return NativeTimerResumeResult(emptyList(), audioFocusDenied = true)
        }
        val resumedSessionIds = resumableSessions.map { session ->
            session.stoppedAtTrackBoundary = false
            ensureFocusedPlayer(session).apply {
                session.syncPauseAtTrackEnd()
                play()
            }
            session.sessionId
        }
        if (resumedSessionIds.isNotEmpty()) {
            progressHeartbeat.ensure()
            statePersistence.ensureTicker()
            statePublisher.publishAllSessionStates()
            statePersistence.persistNow()
            timerResumeFade.start(resumedSessionIds)
        }
        syncForegroundState()
        return NativeTimerResumeResult(resumedSessionIds, audioFocusDenied = false)
    }

    private fun evictPlayersIfNeeded() {
        sessionManager.evictIdlePlayers(
            isIntended = playbackRecovery::isIntended,
            isFocusPending = focusRecovery::isPending,
            isRecoveryPending = playbackRecovery::isPending,
            shouldRetainPlayer = { session ->
                shouldRetainVideoPlayer(session) ||
                    shouldRetainPausedAudioPlayer(session) ||
                    foregroundCoordinator.isHoldingPlaybackStart(session.sessionId)
            },
            beforeRelease = { session ->
                detachPlayerAttachments(session, "idle_session")
            }
        ).forEach { retirePausedSession(it) }
        updateMediaSessionPlayer()
    }

    private fun detachPlayerAttachments(
        session: NativePlaybackSession,
        reason: String,
        keepSessionAlive: Boolean = false
    ) {
        videoOutputs.detachPlayer(session.sessionId)
        val player = session.playerOrNull()
        val paused = notificationHost.pausedSession
        if (keepSessionAlive) {
            mediaSessionHost.parkIfAttached(player, reason)
        } else if (paused != null && paused.sessionId == session.sessionId && mediaSessionHost.isAttachedTo(player)) {
            notificationHost.attachPaused(paused)
        } else if (mediaSessionHost.isAttachedTo(player)) {
            mediaSessionHost.release(reason)
        }
    }

    private fun shouldRetainVideoPlayer(session: NativePlaybackSession): Boolean =
        shouldRetainPausedVideoPlayer(
            session.playerOrNull(), videoOutputs.hasOutput(session.sessionId), session.path
        )

    private fun shouldRetainPausedAudioPlayer(session: NativePlaybackSession): Boolean {
        val player = session.playerOrNull()
        return !playbackSuspended &&
            statePublisher.hasListeners &&
            !hasActivePlayback() &&
            focusedSessionId == session.sessionId &&
            player != null &&
            player.playerError == null &&
            player.playbackState != Player.STATE_ENDED
    }

    private fun retirePausedSession(
        session: NativePlaybackSession,
        allowWarmAudioRetention: Boolean = false
    ): Map<String, Any?> {
        // Keep the loaded decoder across pause and inline/fullscreen output handoff,
        // or keep the focused audio player warm during the idle grace window.
        if (shouldRetainVideoPlayer(session) ||
            (allowWarmAudioRetention && shouldRetainPausedAudioPlayer(session))
        ) {
            session.applyTemporarySpeed(null)
            return checkNotNull(statePublisher.publishSessionState(session.sessionId, includePositionChange = true))
        }
        return retireSession(session, "idle")
    }

    private fun retireSession(session: NativePlaybackSession, processingState: String): Map<String, Any?> {
        detachPlayerAttachments(session, "idle_session")
        statePublisher.cancelScheduledSessionState(session.sessionId)
        val snapshot = sessionManager.releaseIdleSession(
            session, statePersistence, processingState,
            keepSession = notificationHost.pausedSession?.sessionId == session.sessionId,
            publish = statePublisher::publishTerminalSessionState
        )
        usage.update()
        progressHeartbeat.stopIfUnobserved()
        return snapshot
    }

    private fun createNativePlaybackSession(sessionId: String): NativePlaybackSession =
        NativePlaybackSession(
            sessionId = sessionId,
            createPlayer = playerFactory::create,
            logWarn = { message, session, error -> logWarn(message, session, error) },
            loadSpatialResponses = { playerFactory.spatialResponses }
        ).apply { applyFocusDuckMultiplier(focusRecovery.duckMultiplier) }

    private fun focusSession(sessionId: String) {
        if (!sessionManager.contains(sessionId)) return
        if (focusedSessionId == sessionId) return
        focusedSessionId = sessionId
        updateMediaSessionPlayer()
    }

    private fun updateMediaSessionPlayer() = mediaSessionHost.update()

    private fun ensureFocusedPlayer(session: NativePlaybackSession): ExoPlayer {
        val player = mediaSessionHost.ensurePlayer(session)
        videoOutputs.refreshSession(session.sessionId)
        return player
    }

    private fun mediaSessionCandidate(): NativePlaybackSession? = foregroundSession()?.takeUnless {
        notificationHost.pausedSession != null && !hasActivePlayback() && !playbackRecovery.shouldKeepAlive()
    }

    private fun onMediaSessionPlayerCommand(command: Int) {
        val session = mediaSessionCandidate() ?: return
        when (command) {
            Player.COMMAND_STOP -> {
                clearTrackStopForManualCommand(session.sessionId)
                focusRecovery.removePending(session.sessionId)
                clearPlaybackIntent(session.sessionId)
            }
            Player.COMMAND_SEEK_TO_NEXT, Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM,
            Player.COMMAND_SEEK_TO_PREVIOUS, Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM,
            Player.COMMAND_SEEK_TO_MEDIA_ITEM -> clearTrackStopForManualCommand(session.sessionId)
        }
    }

    private fun onMediaSessionSetPlayWhenReady(session: NativePlaybackSession, playWhenReady: Boolean) {
        val sessionId = session.sessionId
        if (sessionManager.get(sessionId) !== session) return
        if (playWhenReady) {
            if (session.playerOrNull()?.playWhenReady == true) {
                clearTrackStopForManualCommand(sessionId)
            } else {
                play(sessionId)
            }
        } else {
            pauseFromMediaControls(sessionId)
        }
    }

    private fun hasActivePlayback(): Boolean = sessionManager.hasActivePlayback()

    private fun markPlaybackIntended(sessionId: String) {
        foregroundCoordinator.settlePlaybackStart(sessionId)
        playbackRecovery.markIntended(sessionId)
    }

    private fun clearPlaybackIntent(sessionId: String) {
        foregroundCoordinator.settlePlaybackStart(sessionId)
        playbackRecovery.clear(sessionId)
    }
    private fun hasPlaybackToKeepAlive(): Boolean {
        return hasActivePlayback() ||
            hasPendingCommandDelivery() || restoreCoordinator.isRestoring ||
            foregroundCoordinator.hasPendingPlaybackStarts ||
            focusRecovery.hasPendingResume() ||
            playbackRecovery.shouldKeepAlive()
    }
    private fun onPlaybackWake(reason: String) {
        if (!hasPlaybackToKeepAlive()) return
        foregroundCoordinator.repairNotificationIfMissing()
        playbackRecovery.trigger(reason)
    }

    private fun foregroundSession(): NativePlaybackSession? =
        sessionManager.foregroundSessionCandidate(playbackRecovery::isIntended)

    private fun shouldHoldCpuWakeLock(): Boolean =
        !playbackSuspended &&
            !focusRecovery.interruptionActive &&
            (playbackRecovery.needsBridgeWakeLock() ||
                restoreCoordinator.isRestoring ||
                hasPendingCommandDelivery() ||
                foregroundCoordinator.hasPendingPlaybackStarts)

    private fun syncWakeLocks() {
        val keepCpu = shouldHoldCpuWakeLock()
        val keepWifi = keepCpu &&
            sessionManager.hasNetworkPlaybackToKeepAlive(playbackRecovery::isIntended)
        wakeLocks.sync(keepCpuAwake = keepCpu, keepWifiAwake = keepWifi)
    }

    private fun onActiveForegroundSync() {
        usage.ensureScheduled()
        if (!focusRecovery.interruptionActive) {
            focusRecovery.requestIfNeeded()
            if (focusRecovery.resumePendingIfPossible("foreground_sync_focus_available")) {
                statePersistence.schedulePersist()
            }
        }
        statePersistence.ensureTicker()
    }

    private fun syncForegroundState() {
        val keepAlive = hasPlaybackToKeepAlive()
        if (keepAlive) pendingIdleExit = null
        if (shouldClearAudioFocusInterruptionState(keepAlive)) {
            focusRecovery.clearInterruptionState()
        }
        statePersistence.onPlaybackActivityChanged()
        foregroundCoordinator.sync()
    }

    private fun establishForegroundPlaybackOrRollback(sessionIds: Collection<String>): Boolean {
        syncWakeLocks()
        if (foregroundCoordinator.startOrUpdate().playbackAllowed) return true
        rollbackPlaybackStart(sessionIds, "foreground_start_failed")
        return false
    }

    private fun rollbackPlaybackStart(sessionIds: Collection<String>, reason: String) {
        sessionIds.forEach { sessionId ->
            focusRecovery.removePending(sessionId)
            clearPlaybackIntent(sessionId)
            sessionManager.get(sessionId)?.apply {
                applyFadeMultiplier(1f)
                playerOrNull()?.pause()
            }
            statePublisher.publishSessionState(sessionId)
        }
        if (!hasPlaybackToKeepAlive()) {
            focusRecovery.abandon(reason = reason)
        }
        statePersistence.persistNow()
        syncForegroundState()
    }

    private fun stopServiceForIdleExit(reason: String, startId: Int = restoreCoordinator.latestStartId) {
        val request = Any()
        pendingIdleExit = request
        // Flush on the process-scoped writer while the service is still alive.
        // New playback or a newer idle request invalidates this stop callback.
        statePersistence.flush {
            if (pendingIdleExit !== request) return@flush
            pendingIdleExit = null
            if (hasPlaybackToKeepAlive()) return@flush
            logInfo("idle_exit_stop_self reason=$reason startId=$startId")
            stoppingForIdleExit = true
            publishController(null)
            if (startId > 0) {
                if (!stopSelfResult(startId)) {
                    stoppingForIdleExit = false
                    publishController(this)
                }
            } else {
                stopSelf()
            }
        }
    }

    private fun releaseIdlePlaybackResources(reason: String) {
        progressHeartbeat.stop()
        statePersistence.stopTicker()
        statePersistence.cancelScheduledPersist()
        playbackRecovery.clearAll()
        notificationHost.pausedSession = null
        videoOutputs.clear()
        sessionManager.allSessions.forEach { retireSession(it, "idle") }
        mediaSessionHost.release(reason)
    }

    private fun cancelDisconnectWindowIdleExit() {
        disconnectWindowIdleRunnable?.let(mainHandler::removeCallbacks)
        disconnectWindowIdleRunnable = null
    }

    private fun scheduleDisconnectWindowIdleExit(startId: Int, delayMs: Long) {
        cancelDisconnectWindowIdleExit()
        val runnable = Runnable {
            disconnectWindowIdleRunnable = null
            if (hasPlaybackToKeepAlive() || focusRecovery.hasActiveDisconnectPendingResume()) {
                return@Runnable
            }
            stopIdleServiceAfterRestore(startId, "disconnect_resume_window_expired")
        }
        disconnectWindowIdleRunnable = runnable
        mainHandler.postDelayed(runnable, delayMs.coerceAtLeast(1_000L))
    }

    private fun stopIdleServiceAfterRestore(startId: Int, reason: String, preserveVideo: Boolean = true) {
        usage.stop()
        val retainVideo = preserveVideo && statePublisher.hasListeners &&
            sessionManager.allSessions.any(::shouldRetainVideoPlayer)
        val paused = if (preserveVideo) notificationHost.pausedSession else null
        val reconnectRemainingMs = if (reason == "idle_no_playback") {
            focusRecovery.remainingDisconnectResumeWindowMs()
        } else {
            null
        }
        val keepForReconnect = reconnectRemainingMs != null
        if (retainVideo || paused != null || keepForReconnect) {
            // A paused video still belongs to the attached UI, even without a surface.
            // Release paused decoders after the grace period. Keep the notified queue in
            // memory so resuming can promote foreground during the system play request.
            // When waiting within the headphone-reconnect window, release active decoders
            // and wake locks while keeping session metadata & route monitoring alive.
            if (keepForReconnect && !retainVideo && paused == null) {
                sessionManager.allSessions.forEach { session ->
                    session.releasePlayer()
                }
                mediaSessionHost.release(reason)
            } else {
                sessionManager.allSessions
                    .filterNot { (retainVideo && shouldRetainVideoPlayer(it)) ||
                        (it.sessionId == paused?.sessionId && it.playerOrNull() == null) ||
                        (keepForReconnect && it.playerOrNull() == null)
                    }
                    .forEach { retireSession(it, "idle") }
            }
            progressHeartbeat.stop()
            statePersistence.stopTicker()
            statePersistence.persistNow()
        } else {
            releaseIdlePlaybackResources(reason)
        }
        focusRecovery.abandon(reason = reason, preserveDisconnectResume = keepForReconnect)
        if (paused != null) {
            notificationHost.attachPaused(paused)
            foregroundCoordinator.demoteToPaused(reason = reason)
        } else {
            foregroundCoordinator.stop(reason = reason)
        }
        if (keepForReconnect) {
            scheduleDisconnectWindowIdleExit(startId, reconnectRemainingMs!!)
        } else {
            cancelDisconnectWindowIdleExit()
            if (!retainVideo && paused == null) stopServiceForIdleExit(reason, startId)
        }
    }

    private fun logInfo(message: String, session: NativePlaybackSession? = null) {
        AppFileLogger.info(applicationContext, LOG_TAG, "$message ${playbackLogState(session)}")
    }

    private fun logWarn(
        message: String,
        session: NativePlaybackSession? = null,
        error: Throwable? = null
    ) = AppFileLogger.warn(applicationContext, LOG_TAG, "$message ${playbackLogState(session)}", error)

    private fun playbackLogState(session: NativePlaybackSession? = null): String =
        "${sessionManager.playbackLogState(session)}foregroundStarted=${foregroundCoordinator.isStarted} " +
            "cpuWakeHeld=${wakeLocks.isCpuWakeHeld} " +
            "wifiWakeHeld=${wakeLocks.isWifiWakeHeld} " +
            "audioFocusHeld=${audioFocusController.isHeld} " +
            "screenInteractive=${progressHeartbeat.isScreenInteractive()} " +
            "deviceIdle=${progressHeartbeat.isDeviceIdleMode()} " +
            "activePlayback=${hasActivePlayback()} " +
            "keepAlivePlayback=${hasPlaybackToKeepAlive()}"

    private fun logSecurityEvent(message: String, error: Throwable?) =
        AppFileLogger.warn(applicationContext, LOG_TAG, message, error)

    private fun okResult(value: Any?): Map<String, Any?> = channelSuccess(value)

    private fun errorResult(message: String) = channelFailure(ChannelErrorCodes.PLAYER_ERROR, message)


}
