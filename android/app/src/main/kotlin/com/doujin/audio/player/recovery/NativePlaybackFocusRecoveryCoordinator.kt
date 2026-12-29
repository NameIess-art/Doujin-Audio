package com.doujin.audio.player.recovery

import android.os.SystemClock
import com.doujin.audio.player.service.NativeAudioFocusAction
import com.doujin.audio.player.service.nativeAudioFocusAction
import com.doujin.audio.player.service.nativeFocusDuckMultiplierAfterAction
import com.doujin.audio.player.service.shouldPreservePendingAudioFocusResume
import com.doujin.audio.player.service.shouldResumePendingAudioFocusPause
import com.doujin.audio.player.service.shouldTrackTransientAudioFocusPause
import com.doujin.audio.player.session.StoredPlaybackBehavior

internal interface NativePlaybackAudioFocusAccess {
    val isHeld: Boolean
    fun requestIfNeeded(): Boolean
    fun abandon(reason: String)
}

internal interface NativePlaybackFocusRecoveryHost {
    fun outputAllowed(): Boolean
    val behavior: StoredPlaybackBehavior
    val playbackSuspended: Boolean
    fun activePlaybackSessionIds(): List<String>
    fun devicePauseTargets(): List<String> = activePlaybackSessionIds()
    fun sessionExists(sessionId: String): Boolean
    fun pause(sessionId: String)
    fun play(sessionId: String)
    fun focus(sessionId: String)
    fun resumeFromHeadphoneReconnect(sessionId: String): Boolean {
        focus(sessionId)
        play(sessionId)
        return true
    }
    fun clearPlaybackIntent(sessionId: String)
    fun clearAllPlaybackRecovery()
    fun applyFocusDuckMultiplier(multiplier: Float)
    fun publishDevicePauseBatch(sessionIds: List<String>) {}
    fun publishAudioDeviceDisconnected(sessionIds: List<String>) {}
    fun devicePauseBatchTargets(): List<String> = devicePauseTargets()
    fun cancelPendingPlaybackStartsForDeviceDisconnect(): List<String> = emptyList()
    fun publishAllSessions()
    fun persistNow()
    fun schedulePersist()
    fun syncForeground()
    fun ensureProgressHeartbeat()
    fun logInfo(message: String)
}

internal class NativePlaybackFocusRecoveryCoordinator(
    private val host: NativePlaybackFocusRecoveryHost,
    private val audioFocus: NativePlaybackAudioFocusAccess,
    private val elapsedRealtimeMs: () -> Long = SystemClock::elapsedRealtime
) {
    private companion object {
        const val HEADPHONE_RECONNECT_RESUME_WINDOW_MS = 10 * 60 * 1000L
    }

    private var transientLossActive = false
    private var duckActive = false
    private val pendingResumeSessionIds = linkedSetOf<String>()
    private val disconnectPausedSessionIds = linkedSetOf<String>()
    private var disconnectPausedAtElapsedMs: Long? = null

    /**
     * True only while playback is intentionally paused for a transient audio
     * focus loss (e.g. a phone call). Soft volume ducking keeps playback active
     * and must not block playback health checks or stall recovery.
     */
    val interruptionActive: Boolean
        get() = transientLossActive

    val isDucking: Boolean
        get() = duckActive

    val duckMultiplier: Float
        get() = if (duckActive) {
            nativeFocusDuckMultiplierAfterAction(1f, NativeAudioFocusAction.DUCK)
        } else {
            1f
        }

    fun requestIfNeeded(): Boolean {
        if (!host.behavior.requestAudioFocus) return true
        if (transientLossActive) return false
        // Soft volume ducking retains focus ownership; interrupting new play/prepare
        // requests here rejects playback instead of ducking alongside notifications.
        if (duckActive) return true
        return audioFocus.requestIfNeeded()
    }

    fun requestForExplicitPlayback(): Boolean {
        clearDisconnectPendingResume()
        if (!host.behavior.requestAudioFocus) return true
        if (duckActive && audioFocus.isHeld) return true
        val granted = audioFocus.requestIfNeeded()
        if (granted && (transientLossActive || duckActive)) {
            transientLossActive = false
            if (duckActive) {
                duckActive = false
                host.applyFocusDuckMultiplier(1f)
            }
            val stalePending = pendingResumeSessionIds.toList()
            pendingResumeSessionIds.clear()
            stalePending.forEach(host::clearPlaybackIntent)
        }
        return granted
    }

    fun onFocusChange(change: Int) {
        if (!host.behavior.requestAudioFocus) {
            host.logInfo("audio_focus_change_ignored mixing_enabled")
            return
        }
        when (val action = nativeAudioFocusAction(
            change,
            pauseOnDuck = host.behavior.pauseOnTransientAudioFocusLoss
        )) {
            NativeAudioFocusAction.PAUSE_AND_CLEAR_INTENT -> pauseAndClear(action)
            NativeAudioFocusAction.PAUSE_AND_RESUME_ON_GAIN -> pauseForTransientLoss(action)
            NativeAudioFocusAction.DUCK -> duck(action)
            NativeAudioFocusAction.RESTORE -> restore(action)
            NativeAudioFocusAction.NONE -> Unit
        }
    }

    fun onPlayWhenReadyChanged(sessionId: String, playWhenReady: Boolean, reason: Int) {
        val preserve = shouldPreservePendingAudioFocusResume(
            playWhenReady,
            transientLossActive,
            sessionId in pendingResumeSessionIds
        )
        if (host.behavior.resumeAfterTransientAudioFocusGain &&
            shouldTrackTransientAudioFocusPause(
                playWhenReady,
                reason,
                transientLossActive,
                host.playbackSuspended
            )
        ) {
            pendingResumeSessionIds += sessionId
        } else if (!preserve) {
            pendingResumeSessionIds -= sessionId
        }
    }

    fun resumePendingIfPossible(trigger: String): Boolean {
        if (!shouldResumePendingAudioFocusPause(
                audioFocus.isHeld,
                hasPendingResume(),
                host.playbackSuspended
            )
        ) return false
        if (!host.outputAllowed()) {
            onAudioDeviceDisconnected()
            return false
        }
        val sessionIds = takePendingResumeSessions()
        if (sessionIds.isEmpty()) return false
        host.logInfo("audio_focus_pending_resume trigger=$trigger sessionCount=${sessionIds.size}")
        sessionIds.forEach { id -> host.focus(id); host.play(id) }
        host.publishAllSessions()
        host.ensureProgressHeartbeat()
        return true
    }

    fun hasPendingResume(): Boolean = pendingResumeSessionIds.any(host::sessionExists)

    fun isPending(sessionId: String): Boolean = sessionId in pendingResumeSessionIds

    fun removePending(sessionId: String) {
        pendingResumeSessionIds -= sessionId
        disconnectPausedSessionIds -= sessionId
        if (disconnectPausedSessionIds.isEmpty()) disconnectPausedAtElapsedMs = null
    }

    fun clearDisconnectPendingResume() {
        disconnectPausedSessionIds.clear()
        disconnectPausedAtElapsedMs = null
    }

    fun hasActiveDisconnectPendingResume(): Boolean =
        remainingDisconnectResumeWindowMs() != null

    fun remainingDisconnectResumeWindowMs(): Long? {
        if (!host.behavior.resumeOnHeadphoneReconnect || host.playbackSuspended) {
            clearDisconnectPendingResume()
            return null
        }
        val pausedAt = disconnectPausedAtElapsedMs ?: return null
        val remaining = HEADPHONE_RECONNECT_RESUME_WINDOW_MS - (elapsedRealtimeMs() - pausedAt)
        if (remaining <= 0L || disconnectPausedSessionIds.none(host::sessionExists)) {
            clearDisconnectPendingResume()
            return null
        }
        return remaining
    }

    fun onHeadphoneRouteConnected(): Boolean {
        if (remainingDisconnectResumeWindowMs() == null) return false
        if (!host.outputAllowed()) return false
        val sessionIds = disconnectPausedSessionIds.filter(host::sessionExists)
        clearDisconnectPendingResume()
        if (sessionIds.isEmpty()) return false
        host.logInfo("headphone_reconnect_auto_resume sessionCount=${sessionIds.size}")
        var resumedAny = false
        for (id in sessionIds) {
            if (host.resumeFromHeadphoneReconnect(id)) {
                resumedAny = true
            }
        }
        if (resumedAny) {
            host.publishAllSessions()
            host.ensureProgressHeartbeat()
        }
        return resumedAny
    }

    fun takePendingResumeSessions(): List<String> =
        pendingResumeSessionIds.filter(host::sessionExists).also { pendingResumeSessionIds.clear() }

    fun clearInterruptionState() {
        transientLossActive = false
        duckActive = false
        pendingResumeSessionIds.clear()
        host.applyFocusDuckMultiplier(1f)
    }

    fun abandon(reason: String, preserveDisconnectResume: Boolean = false) {
        clearInterruptionState()
        if (!preserveDisconnectResume) {
            clearDisconnectPendingResume()
        }
        audioFocus.abandon(reason)
    }

    fun onAudioDeviceDisconnected() {
        if (!host.behavior.headphonesOnly && !host.behavior.pauseOnAudioDeviceDisconnect) {
            host.logInfo("audio_device_disconnect_continue")
            return
        }
        val pausedIds = host.devicePauseTargets().distinct()
        val publishedIds = host.devicePauseBatchTargets().filter { it in pausedIds }.distinct()
        clearInterruptionState()
        host.clearAllPlaybackRecovery()
        val cancelledIds = host.cancelPendingPlaybackStartsForDeviceDisconnect()
        val disconnectedIds = (pausedIds + cancelledIds).distinct()
        if (host.behavior.resumeOnHeadphoneReconnect && pausedIds.isNotEmpty()) {
            disconnectPausedSessionIds.clear()
            disconnectPausedSessionIds += pausedIds
            disconnectPausedAtElapsedMs = elapsedRealtimeMs()
        } else {
            clearDisconnectPendingResume()
        }
        pausedIds.forEach { sessionId ->
            host.clearPlaybackIntent(sessionId)
            host.pause(sessionId)
        }
        host.publishAllSessions()
        host.publishDevicePauseBatch(publishedIds)
        host.publishAudioDeviceDisconnected(disconnectedIds)
        host.persistNow()
        host.syncForeground()
    }

    private fun pauseAndClear(action: NativeAudioFocusAction) {
        transientLossActive = false
        duckActive = false
        pendingResumeSessionIds.clear()
        clearDisconnectPendingResume()
        host.clearAllPlaybackRecovery()
        applyDuck(action)
        host.activePlaybackSessionIds().forEach(host::pause)
        host.publishAllSessions()
        host.persistNow()
        host.syncForeground()
    }

    private fun pauseForTransientLoss(action: NativeAudioFocusAction) {
        val shouldResumeOnGain = host.behavior.resumeAfterTransientAudioFocusGain
        transientLossActive = shouldResumeOnGain
        if (duckActive) applyDuck(action)
        duckActive = false
        val ids = host.activePlaybackSessionIds()
        if (shouldResumeOnGain) {
            pendingResumeSessionIds += ids
        } else {
            pendingResumeSessionIds.clear()
            ids.forEach(host::clearPlaybackIntent)
        }
        ids.forEach(host::pause)
        host.publishAllSessions()
        host.schedulePersist()
        host.syncForeground()
    }

    private fun duck(action: NativeAudioFocusAction) {
        transientLossActive = false
        duckActive = true
        applyDuck(action)
        host.logInfo("audio_focus_duck")
        host.publishAllSessions()
        host.schedulePersist()
        host.syncForeground()
    }

    private fun restore(action: NativeAudioFocusAction) {
        transientLossActive = false
        val restoreDuck = duckActive
        duckActive = false
        if (restoreDuck) {
            applyDuck(action)
            host.publishAllSessions()
        }
        val resumed = if (host.behavior.resumeAfterTransientAudioFocusGain) {
            resumePendingIfPossible("audio_focus_gain")
        } else {
            val pausedIds = pendingResumeSessionIds.toList()
            pendingResumeSessionIds.clear()
            pausedIds.forEach(host::clearPlaybackIntent)
            pausedIds.isNotEmpty()
        }
        if (resumed || restoreDuck) {
            host.schedulePersist()
            host.syncForeground()
        }
    }

    private fun applyDuck(action: NativeAudioFocusAction) {
        host.applyFocusDuckMultiplier(nativeFocusDuckMultiplierAfterAction(1f, action))
    }
}
