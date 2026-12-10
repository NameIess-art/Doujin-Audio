@file:androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])

package com.doujin.audio.player.session

import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import com.doujin.audio.player.common.NativePlayerEventCallbacks
import com.doujin.audio.player.service.playWhenReadyReasonName
import com.doujin.audio.player.notification.NativePlaybackNotificationHost
import com.doujin.audio.player.recovery.NativePlaybackFocusRecoveryCoordinator
import com.doujin.audio.player.recovery.NativePlaybackRecoveryController
import com.doujin.audio.player.service.isCandidateFallbackPlaybackErrorCode
import com.doujin.audio.player.service.isPlayerRebuildRequiredForErrorCode
import com.doujin.audio.player.service.isRecoverablePlaybackErrorCode
import com.doujin.audio.player.service.shouldClearPlaybackIntentForPlayWhenReadyChange
import com.doujin.audio.player.service.NativePlaybackForegroundCoordinator

internal class NativePlaybackSessionEvents(
    private val sessions: NativePlaybackSessionManager,
    private val usage: NativePlaybackUsageCheckpoint,
    private val timerExecution: NativePlaybackTimerExecution,
    private val playbackRecovery: NativePlaybackRecoveryController,
    private val focusRecovery: NativePlaybackFocusRecoveryCoordinator,
    private val notificationHost: NativePlaybackNotificationHost,
    private val foregroundCoordinator: NativePlaybackForegroundCoordinator,
    private val statePublisher: NativePlaybackStatePublisher,
    private val statePersistence: NativePlaybackStatePersistenceCoordinator,
    private val isScreenInteractive: () -> Boolean,
    private val hasPlaybackToKeepAlive: () -> Boolean,
    private val clearPlaybackIntent: (String) -> Unit,
    private val retireCompletedSession: (NativePlaybackSession) -> Unit,
    private val updateMediaSession: () -> Unit,
    private val capturePausedNotification: (NativePlaybackSession?) -> Unit,
    private val syncForeground: () -> Unit,
    private val logInfo: (String, NativePlaybackSession?) -> Unit
) : NativePlayerEventCallbacks {
    override fun onPlayerEvents(sessionId: String, positionChanged: Boolean) =
        statePublisher.scheduleSessionState(sessionId, positionChanged)

    override fun onPlaybackStateChanged(sessionId: String, playbackState: Int) {
        usage.update()
        if (playbackState == Player.STATE_ENDED) {
            sessions.get(sessionId)?.markTrackStopBoundary()
            timerExecution.onTrackEnded(sessionId, timerExecution.generationFor(sessionId))
            clearPlaybackIntent(sessionId)
            focusRecovery.removePending(sessionId)
            if (notificationHost.pausedSession?.sessionId == sessionId) {
                notificationHost.pausedSession = null
            }
            sessions.get(sessionId)?.let { retireCompletedSession(it) }
            updateMediaSession()
        } else if (!isScreenInteractive()) {
            playbackRecovery.rescheduleHealthCheckIfNeeded()
        }
        logInfo(
            "player_state_changed state=${playbackStateName(playbackState)}",
            sessions.get(sessionId)
        )
        statePersistence.schedulePersist()
        syncForeground()
    }

    override fun onMediaItemTransition(sessionId: String, reason: Int) {
        usage.update()
        val session = sessions.get(sessionId)
        session?.onMediaItemTransition()
        playbackRecovery.onMediaItemTransition(sessionId, reason)
        if (!hasPlaybackToKeepAlive() && session != null && notificationHost.pausedSession?.sessionId == sessionId) {
            notificationHost.updatePausedSession(session)
            foregroundCoordinator.refreshPausedNotification()
        }
        logInfo(
            "player_media_item_transition reason=$reason",
            session
        )
        statePersistence.persistNow()
        syncForeground()
    }

    override fun onPlayWhenReadyChanged(
        sessionId: String,
        playWhenReady: Boolean,
        reason: Int
    ) {
        if (shouldClearPlaybackIntentForPlayWhenReadyChange(playWhenReady, reason)) {
            focusRecovery.removePending(sessionId)
            clearPlaybackIntent(sessionId)
        }
        var stoppedByTimer = false
        if (!playWhenReady && reason == Player.PLAY_WHEN_READY_CHANGE_REASON_END_OF_MEDIA_ITEM) {
            val session = sessions.get(sessionId)
            stoppedByTimer = session?.timerStopAfterCurrentTrack == true
            session?.markTrackStopBoundary()
            timerExecution.onTrackEnded(sessionId, timerExecution.generationFor(sessionId))
        }
        focusRecovery.onPlayWhenReadyChanged(sessionId, playWhenReady, reason)
        if (!playWhenReady &&
            !stoppedByTimer &&
            reason != Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST &&
            !hasPlaybackToKeepAlive() &&
            notificationHost.pausedSession == null
        ) {
            capturePausedNotification(sessions.get(sessionId))
        }
        if (!isScreenInteractive()) {
            playbackRecovery.rescheduleHealthCheckIfNeeded()
        }
        logInfo(
            "player_play_when_ready_changed playWhenReady=$playWhenReady " +
                "reason=${playWhenReadyReasonName(reason)}",
            sessions.get(sessionId)
        )
        statePersistence.schedulePersist()
        syncForeground()
    }

    override fun onIsPlayingChanged(sessionId: String, isPlaying: Boolean) {
        usage.update()
        if (!isScreenInteractive()) {
            playbackRecovery.rescheduleHealthCheckIfNeeded()
        }
        logInfo("player_is_playing_changed isPlaying=$isPlaying", sessions.get(sessionId))
        statePersistence.schedulePersist()
        syncForeground()
    }

    override fun onPlayerError(sessionId: String, error: PlaybackException) {
        focusRecovery.removePending(sessionId)
        playbackRecovery.onPlayerError(
            sessionId = sessionId,
            recoverable = isRecoverablePlaybackErrorCode(error.errorCode),
            candidateFallbackEligible = isCandidateFallbackPlaybackErrorCode(error.errorCode),
            rebuildPlayer = isPlayerRebuildRequiredForErrorCode(error.errorCode),
            errorCodeName = error.errorCodeName
        )
    }
}
