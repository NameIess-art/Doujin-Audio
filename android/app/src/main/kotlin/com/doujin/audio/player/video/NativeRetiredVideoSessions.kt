package com.doujin.audio.player.video

import android.os.Handler
import android.os.MessageQueue
import androidx.media3.common.Player
import com.doujin.audio.player.session.NativePlaybackSession

internal class NativeRetiredVideoSessions(
    private val handler: Handler,
    private val videoOutputs: NativeVideoOutputRegistry<Player>,
    private val onReleaseFailure: (NativePlaybackSession, Exception) -> Unit
) {
    private companion object {
        const val MAX_RELEASE_DELAY_MS = 50L
    }

    private val sessions = ArrayDeque<NativePlaybackSession>()
    private val releasePending = Runnable(::releaseAll)
    private val releaseWhenIdle = MessageQueue.IdleHandler {
        releaseAll()
        false
    }

    fun deferRelease(session: NativePlaybackSession) {
        session.playerOrNull()?.pause()
        val needsSchedule = sessions.isEmpty()
        sessions.addLast(session)
        if (needsSchedule) {
            // Both PlayerView and ExoPlayer need the main looper. Let the
            // removal reply leave the command stack before cleanup.
            handler.looper.queue.addIdleHandler(releaseWhenIdle)
            handler.postDelayed(releasePending, MAX_RELEASE_DELAY_MS)
        }
    }

    fun releaseAll() {
        handler.looper.queue.removeIdleHandler(releaseWhenIdle)
        handler.removeCallbacks(releasePending)
        while (sessions.isNotEmpty()) {
            val session = sessions.removeFirst()
            try {
                try {
                    session.playerOrNull()?.let { videoOutputs.detachPlayer(session.sessionId, it) }
                } finally {
                    session.release()
                }
            } catch (error: Exception) {
                onReleaseFailure(session, error)
            }
        }
    }
}
