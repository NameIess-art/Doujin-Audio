package com.doujin.audio.player.effects

import android.os.Handler
import com.doujin.audio.player.session.NativePlaybackSession

internal class NativePlaybackSoftFade(
    private val mainHandler: Handler,
    private val sessionLookup: (String) -> NativePlaybackSession?,
    private val isPlaybackIntended: (String) -> Boolean
) {
    private val runnables = HashMap<String, Runnable>()
    private val generations = HashMap<String, Int>()

    fun cancel(sessionId: String) {
        generations[sessionId] = (generations[sessionId] ?: 0) + 1
        runnables.remove(sessionId)?.let(mainHandler::removeCallbacks)
    }

    fun startFadeIn(sessionId: String) {
        cancel(sessionId)
        val gen = generations[sessionId] ?: 0
        val totalSteps = 6
        val stepDelayMs = 30L
        var step = 1
        lateinit var runnable: Runnable
        runnable = Runnable {
            if (generations[sessionId] != gen) return@Runnable
            val session = sessionLookup(sessionId)
            if (session == null || !isPlaybackIntended(sessionId)) {
                runnables.remove(sessionId)
                return@Runnable
            }
            val fraction = (step.toFloat() / totalSteps.toFloat()).coerceIn(0f, 1f)
            val multiplier = 0.15f + 0.85f * fraction * fraction
            session.applySoftTransitionMultiplier(multiplier)
            if (step < totalSteps) {
                step++
                mainHandler.postDelayed(runnable, stepDelayMs)
            } else {
                runnables.remove(sessionId)
            }
        }
        runnables[sessionId] = runnable
        mainHandler.postDelayed(runnable, stepDelayMs)
    }

    fun startFadeOutAndPause(
        sessionId: String,
        session: NativePlaybackSession,
        onPaused: (NativePlaybackSession) -> Unit
    ) {
        cancel(sessionId)
        val gen = generations[sessionId] ?: 0
        val totalSteps = 6
        val stepDelayMs = 28L
        var step = 1
        lateinit var runnable: Runnable
        runnable = Runnable {
            if (generations[sessionId] != gen) return@Runnable
            val liveSession = sessionLookup(sessionId)
            if (liveSession !== session || isPlaybackIntended(sessionId)) {
                runnables.remove(sessionId)
                return@Runnable
            }
            val remaining = (1f - step.toFloat() / totalSteps.toFloat()).coerceIn(0f, 1f)
            liveSession.applySoftTransitionMultiplier(remaining * remaining)
            if (step < totalSteps) {
                step++
                mainHandler.postDelayed(runnable, stepDelayMs)
            } else {
                runnables.remove(sessionId)
                liveSession.playerOrNull()?.pause()
                liveSession.applySoftTransitionMultiplier(1f)
                onPaused(liveSession)
            }
        }
        runnables[sessionId] = runnable
        mainHandler.postDelayed(runnable, stepDelayMs)
    }
}
