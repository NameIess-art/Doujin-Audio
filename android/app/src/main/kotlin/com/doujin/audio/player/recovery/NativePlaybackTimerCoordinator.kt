package com.doujin.audio.player.recovery

import android.content.Context
import android.os.Handler
import android.os.SystemClock
import androidx.media3.exoplayer.ExoPlayer
import com.doujin.audio.player.effects.NativePlaybackResumeFade
import com.doujin.audio.player.notification.NativePlaybackNotificationHost
import com.doujin.audio.player.service.NativePlaybackProgressHeartbeatCoordinator
import com.doujin.audio.player.service.NativeTimerPauseResult
import com.doujin.audio.player.service.NativeTimerResumeResult
import com.doujin.audio.player.session.NativePlaybackSession
import com.doujin.audio.player.session.NativePlaybackSessionManager
import com.doujin.audio.player.session.NativePlaybackStatePersistenceCoordinator
import com.doujin.audio.player.session.NativePlaybackStatePublisher
import com.doujin.audio.player.session.NativePlaybackStateStore
import com.doujin.audio.player.session.NativePlaybackTimerExecution

internal class NativePlaybackTimerCoordinator(
    private val context: Context,
    private val mainHandler: Handler,
    private val sessionManager: NativePlaybackSessionManager,
    private val focusRecovery: NativePlaybackFocusRecoveryCoordinator,
    private val playbackRecovery: NativePlaybackRecoveryController,
    private val notificationHost: NativePlaybackNotificationHost,
    private val timerExecution: NativePlaybackTimerExecution,
    private val timerResumeFade: NativePlaybackResumeFade,
    private val statePublisher: NativePlaybackStatePublisher,
    private val statePersistence: NativePlaybackStatePersistenceCoordinator,
    private val progressHeartbeat: NativePlaybackProgressHeartbeatCoordinator,
    private val isPlaybackOutputAllowed: () -> Boolean,
    private val ensurePlaybackBehaviorReady: () -> Unit,
    private val clearPlaybackIntent: (String) -> Unit,
    private val markPlaybackIntended: (String) -> Unit,
    private val pauseSessionForTimer: (String) -> Unit,
    private val setPlaybackSuspended: (Boolean) -> Unit,
    private val focusSession: (String) -> Unit,
    private val ensureFocusedPlayer: (NativePlaybackSession) -> ExoPlayer,
    private val establishForegroundPlaybackOrRollback: (Collection<String>) -> Boolean,
    private val rollbackPlaybackStart: (Collection<String>, String) -> Unit,
    private val syncForegroundState: () -> Unit,
    private val logWarn: (String, NativePlaybackSession?) -> Unit
) {
    private var disconnectWindowIdleRunnable: Runnable? = null

    fun cancelDisconnectWindowIdleExit() {
        disconnectWindowIdleRunnable?.let(mainHandler::removeCallbacks)
        disconnectWindowIdleRunnable = null
    }

    fun scheduleDisconnectWindowIdleExit(
        delayMs: Long,
        shouldKeepAlive: () -> Boolean,
        onExpired: () -> Unit
    ) {
        cancelDisconnectWindowIdleExit()
        val runnable = Runnable {
            disconnectWindowIdleRunnable = null
            if (shouldKeepAlive()) return@Runnable
            onExpired()
        }
        disconnectWindowIdleRunnable = runnable
        mainHandler.postDelayed(runnable, delayMs.coerceAtLeast(1_000L))
    }

    fun pausePlayingSessions(generation: Int, stopAfterCurrentTrack: Boolean): NativeTimerPauseResult {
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
        sessionIds.forEach(clearPlaybackIntent)
        immediatePauseTargets.forEach(pauseSessionForTimer)
        if (trackEndTargets.isNotEmpty()) timerExecution.arm(trackEndTargets, generation)
        if (sessionIds.isNotEmpty()) {
            statePublisher.publishAllSessionStates()
            statePersistence.persistNow()
        }
        syncForegroundState()
        return NativeTimerPauseResult(sessionIds, waitingForTrackEnd = trackEndTargets.isNotEmpty())
    }

    fun resumeAfterServiceRestart(sessionId: String) {
        if (!isPlaybackOutputAllowed()) return
        val session = sessionManager.get(sessionId) ?: return
        if (sessionId in NativePlaybackStateStore.loadPausedSessionIds(context)) return
        val timer = NativePlaybackStateStore.loadTimerRuntimeState(context)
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

    fun resumeSessions(sessionIds: List<String>): NativeTimerResumeResult {
        ensurePlaybackBehaviorReady()
        if (sessionIds.isEmpty() || !isPlaybackOutputAllowed()) {
            return NativeTimerResumeResult(emptyList(), audioFocusDenied = false)
        }
        setPlaybackSuspended(false)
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
}
