package com.doujin.audio.player.notification

import com.doujin.audio.MainActivity
import com.doujin.audio.common.*
import com.doujin.audio.player.service.*
import com.doujin.audio.player.session.*

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import androidx.annotation.VisibleForTesting
import android.os.SystemClock
import java.util.Calendar
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class PlaybackTimerAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (!isPlaybackTimerAlarmAction(action)) return
        PlaybackTimerAlarmScheduler.logInfo(
            context,
            "receiver_on_receive action=$action"
        )
        val generation = intent.getIntExtra(
            PlaybackTimerAlarmScheduler.extraGeneration,
            Int.MIN_VALUE
        ).takeIf { it != Int.MIN_VALUE }
        val autoResumeAttempt = intent.getIntExtra(
            PlaybackTimerAlarmScheduler.extraAutoResumeAttempt,
            0
        ).coerceAtLeast(0)
        PlaybackTimerAlarmScheduler.executeNow(
            context = context.applicationContext,
            action = action,
            generation = generation,
            autoResumeAttempt = autoResumeAttempt,
            pendingResult = goAsync(),
            deliveryWakeLock = PlaybackTimerAlarmScheduler.acquireDeliveryWakeLock(context)
        )
    }
}

object PlaybackTimerAlarmScheduler {
    const val actionTimerExpired = PlaybackTimerAlarmProtocol.actionTimerExpired
    const val actionAutoResume = PlaybackTimerAlarmProtocol.actionAutoResume
    const val extraGeneration = PlaybackTimerAlarmProtocol.extraGeneration
    const val extraAutoResumeAttempt = PlaybackTimerAlarmProtocol.extraAutoResumeAttempt
    const val resultExecuted = PlaybackTimerAlarmProtocol.resultExecuted
    const val resultStale = PlaybackTimerAlarmProtocol.resultStale
    const val resultFailed = PlaybackTimerAlarmProtocol.resultFailed

    private const val logTag = "PlaybackTimerAlarm"
    private const val timerRequestCode = 32001
    private const val autoResumeRequestCode = 32002
    private const val autoResumeRetryDelayMs = 30_000L

    internal fun executeOnTimerExecutor(task: () -> Unit) {
        timerRecoveryExecutor.execute(task)
    }

    @VisibleForTesting
    internal fun awaitPendingForTest(timeoutMs: Long = 10_000L): Boolean {
        val latch = CountDownLatch(1)
        timerRecoveryExecutor.execute { latch.countDown() }
        return latch.await(timeoutMs, TimeUnit.MILLISECONDS)
    }

    private val mainHandler by lazy { Handler(Looper.getMainLooper()) }
    private val timerRecoveryExecutor by lazy {
        Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "PlaybackTimerRecovery").apply { isDaemon = true }
        }
    }

    private fun commandDelivery(context: Context): PlaybackTimerCommandDelivery {
        val appContext = context.applicationContext
        return PlaybackTimerCommandDelivery(
            startService = {
                NativePlaybackService.ensureStarted(appContext, requireForegroundBootstrap = true)?.let { service ->
                    { action, runtime, _, attempt, complete ->
                        when (action) {
                            actionTimerExpired -> {
                                executeTimerExpired(appContext, service, runtime, complete)
                            }
                            actionAutoResume -> {
                                executeAutoResume(appContext, service, runtime, attempt, complete)
                            }
                            else -> complete(resultFailed)
                        }
                    }
                }
            },
            loadRuntimeState = { NativePlaybackStateStore.loadTimerRuntimeState(appContext) },
            postDelayed = { task, delay -> mainHandler.postDelayed(task, delay) },
            beginCommandDelivery = NativePlaybackService::beginCommandDelivery,
            endCommandDelivery = NativePlaybackService::endCommandDelivery,
            logInfo = { logInfo(appContext, it) },
            logWarn = { message, error -> logWarn(appContext, message, error) },
            elapsedNow = SystemClock::elapsedRealtime,
            wallNow = System::currentTimeMillis,
            loadRuntimeStateAsync = { callback ->
                executeOnTimerExecutor {
                    val state = NativePlaybackStateStore.loadTimerRuntimeState(appContext)
                    mainHandler.post { callback(state) }
                }
            }
        )
    }

    fun acquireDeliveryWakeLock(context: Context): PowerManager.WakeLock? = try {
        val manager = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
        manager?.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            "${context.packageName}:playback_timer_delivery"
        )?.apply {
            setReferenceCounted(false)
            acquire(15_000L)
        }
    } catch (_: Exception) {
        null
    }

    fun syncAsync(
        context: Context,
        timerModeIndex: Int?,
        durationMs: Long?,
        waitingForPlayback: Boolean,
        timerEndsAtWallClockMs: Long?,
        autoResumeEnabled: Boolean,
        autoResumeHour: Int,
        autoResumeMinute: Int,
        autoResumeAtMs: Long?,
        pausedSessionIds: List<String>,
        generation: Int,
        timerCandidateSessionIds: List<String>,
        stopAfterCurrentTrack: Boolean,
        onComplete: (Exception?) -> Unit
    ) {
        val shouldCancelTrackStop =
            timerEndsAtWallClockMs != null || pausedSessionIds.isEmpty() || !stopAfterCurrentTrack
        val appContext = context.applicationContext
        executeOnTimerExecutor {
            val error = try {
                sync(
                    context = appContext,
                    timerModeIndex = timerModeIndex,
                    durationMs = durationMs,
                    waitingForPlayback = waitingForPlayback,
                    timerEndsAtWallClockMs = timerEndsAtWallClockMs,
                    autoResumeEnabled = autoResumeEnabled,
                    autoResumeHour = autoResumeHour,
                    autoResumeMinute = autoResumeMinute,
                    autoResumeAtMs = autoResumeAtMs,
                    pausedSessionIds = pausedSessionIds,
                    generation = generation,
                    timerCandidateSessionIds = timerCandidateSessionIds,
                    stopAfterCurrentTrack = stopAfterCurrentTrack,
                    cancelTrackStop = false
                )
                null
            } catch (error: Exception) {
                error
            }
            mainHandler.post {
                val completionError = error ?: try {
                    if (shouldCancelTrackStop) {
                        // An expiry may have armed a track stop while this update was queued.
                        val current = NativePlaybackStateStore.loadTimerRuntimeState(appContext)
                        if (current == null || (current.generation == generation &&
                                current.timerEndsAtWallClockMs == timerEndsAtWallClockMs)
                        ) {
                            NativePlaybackService.controller()?.cancelTimerStopAfterCurrentTrack()
                        }
                    }
                    null
                } catch (failure: Exception) {
                    failure
                }
                onComplete(completionError)
            }
        }
    }

    fun sync(
        context: Context,
        timerModeIndex: Int?,
        durationMs: Long?,
        waitingForPlayback: Boolean,
        timerEndsAtWallClockMs: Long?,
        autoResumeEnabled: Boolean,
        autoResumeHour: Int,
        autoResumeMinute: Int,
        autoResumeAtMs: Long?,
        pausedSessionIds: List<String>,
        generation: Int,
        timerCandidateSessionIds: List<String>,
        stopAfterCurrentTrack: Boolean,
        cancelTrackStop: Boolean = true
    ) {
        if (autoResumeAtMs != null &&
            NativePlaybackStateStore.hasCompletedAutoResume(context, generation, autoResumeAtMs)
        ) return
        if (cancelTrackStop && (timerEndsAtWallClockMs != null || pausedSessionIds.isEmpty() || !stopAfterCurrentTrack)) {
            NativePlaybackService.controller()?.cancelTimerStopAfterCurrentTrack()
        }
        logInfo(
            context,
            "sync timerMode=$timerModeIndex durationMs=$durationMs " +
                "waiting=$waitingForPlayback timerEndsAt=$timerEndsAtWallClockMs " +
                "autoResumeEnabled=$autoResumeEnabled autoResumeAt=$autoResumeAtMs " +
                "pausedSessionCount=${pausedSessionIds.size} generation=$generation"
        )
        val runtimeState = StoredPlaybackTimerRuntimeState(
            timerModeIndex = timerModeIndex,
            durationMs = durationMs,
            waitingForPlayback = waitingForPlayback,
            timerEndsAtWallClockMs = timerEndsAtWallClockMs,
            timerEndsElapsedRealtimeMs = timerEndsAtWallClockMs?.let(::elapsedTriggerFromWallClock),
            autoResumeEnabled = autoResumeEnabled,
            autoResumeHour = autoResumeHour,
            autoResumeMinute = autoResumeMinute,
            autoResumeAtMs = autoResumeAtMs,
            pausedSessionIds = pausedSessionIds,
            generation = generation,
            stopAfterCurrentTrack = stopAfterCurrentTrack
        )
        if (runtimeState.hasRuntime) {
            NativePlaybackStateStore.clearCompletedTimerGeneration(context)
            NativePlaybackStateStore.saveTimerRuntimeState(context, runtimeState)
        } else {
            if (NativePlaybackStateStore.loadCompletedTimerGeneration(context) != generation) {
                NativePlaybackStateStore.clearCompletedTimerGeneration(context)
            }
            NativePlaybackStateStore.clearTimerRuntimeState(context)
        }
        if (pausedSessionIds.isNotEmpty()) {
            NativePlaybackStateStore.storePausedSessionIds(context, pausedSessionIds)
        } else {
            NativePlaybackStateStore.clearPausedSessionIds(context)
        }

        if (timerEndsAtWallClockMs != null) {
            NativePlaybackStateStore.storeTimerCandidateSessionIds(
                context,
                timerCandidateSessionIds
            )
            scheduleAlarm(
                context, actionTimerExpired, timerRequestCode,
                triggerMs = runtimeState.timerEndsElapsedRealtimeMs
                    ?: elapsedTriggerFromWallClock(timerEndsAtWallClockMs),
                generation = generation
            )
        } else {
            cancelAlarm(context, actionTimerExpired, timerRequestCode)
            if (autoResumeAtMs == null) {
                NativePlaybackStateStore.clearTimerCandidateSessionIds(context)
            }
        }

        syncAutoResumeAlarm(context, autoResumeAtMs, generation)
    }

    fun rescheduleFromStoredState(
        context: Context,
        reasonAction: String? = null
    ) {
        var runtimeState = NativePlaybackStateStore.loadTimerRuntimeState(context)
        if (runtimeState == null || !runtimeState.hasRuntime) {
            cancelAlarm(context, actionTimerExpired, timerRequestCode)
            cancelAlarm(context, actionAutoResume, autoResumeRequestCode)
            NativePlaybackStateStore.clearTimerRuntimeState(context)
            return
        }

        if (runtimeState.autoResumeAtMs != null &&
            NativePlaybackStateStore.hasCompletedAutoResume(
                context,
                runtimeState.generation,
                runtimeState.autoResumeAtMs
            )
        ) {
            cancelAlarm(context, actionTimerExpired, timerRequestCode)
            cancelAlarm(context, actionAutoResume, autoResumeRequestCode)
            NativePlaybackStateStore.clearTimerRuntimeState(context)
            NativePlaybackStateStore.clearPausedSessionIds(context)
            NativePlaybackStateStore.clearTimerCandidateSessionIds(context)
            return
        }

        if (runtimeState.autoResumeEnabled &&
            runtimeState.pausedSessionIds.isNotEmpty() &&
            runtimeState.autoResumeAtMs != null
        ) {
            val shouldRecalculateAutoResume =
                shouldRecalculateAutoResumeAfterSystemEvent(reasonAction)
            if (shouldRecalculateAutoResume) {
                val nextAutoResumeAtMs = nextClockTimeMillis(
                    nowWallClockMs = System.currentTimeMillis(),
                    hour = runtimeState.autoResumeHour,
                    minute = runtimeState.autoResumeMinute
                )
                if (runtimeState.autoResumeAtMs != nextAutoResumeAtMs) {
                    runtimeState = runtimeState.copy(autoResumeAtMs = nextAutoResumeAtMs)
                    NativePlaybackStateStore.saveTimerRuntimeState(context, runtimeState)
                }
            }
        }

        if (runtimeState.timerEndsAtWallClockMs != null) {
            val triggerElapsedRealtimeMs = when (reasonAction) {
                Intent.ACTION_BOOT_COMPLETED,
                Intent.ACTION_MY_PACKAGE_REPLACED -> {
                    elapsedTriggerFromWallClock(runtimeState.timerEndsAtWallClockMs)
                }
                else -> {
                    runtimeState.timerEndsElapsedRealtimeMs
                        ?: elapsedTriggerFromWallClock(runtimeState.timerEndsAtWallClockMs)
                }
            }
            if (runtimeState.timerEndsElapsedRealtimeMs != triggerElapsedRealtimeMs) {
                // BOOT establishes a new monotonic clock origin; later broadcasts reuse it.
                runtimeState = runtimeState.copy(timerEndsElapsedRealtimeMs = triggerElapsedRealtimeMs)
                NativePlaybackStateStore.saveTimerRuntimeState(context, runtimeState)
            }
            scheduleAlarm(context, actionTimerExpired, timerRequestCode,
                triggerElapsedRealtimeMs, runtimeState.generation)
        } else {
            cancelAlarm(context, actionTimerExpired, timerRequestCode)
        }

        syncAutoResumeAlarm(context, runtimeState.autoResumeAtMs, runtimeState.generation)
    }

    fun executeNow(
        context: Context,
        action: String,
        generation: Int?,
        autoResumeAttempt: Int = 0,
        pendingResult: BroadcastReceiver.PendingResult? = null,
        deliveryWakeLock: PowerManager.WakeLock? = null,
        onComplete: ((String) -> Unit)? = null
    ) = commandDelivery(context).executeNow(action, generation, autoResumeAttempt) { outcome ->
        try {
            pendingResult?.finish()
        } finally {
            try {
                if (deliveryWakeLock?.isHeld == true) deliveryWakeLock.release()
            } catch (_: RuntimeException) {
            } finally {
                onComplete?.invoke(outcome)
            }
        }
    }

    fun startWaitingTriggerTimerIfNeeded(
        context: Context,
        sessionId: String
    ): StoredPlaybackTimerRuntimeState? {
        val appContext = context.applicationContext
        val updated = NativePlaybackStateStore.withTimerState {
            val current = NativePlaybackStateStore.loadTimerRuntimeState(appContext)
                ?: return@withTimerState null
            val durationMs = current.durationMs
            if (!current.waitingForPlayback ||
                current.timerEndsAtWallClockMs != null ||
                durationMs == null ||
                durationMs <= 0L
            ) {
                return@withTimerState null
            }
            val nowWallMs = System.currentTimeMillis()
            val endsAtWallMs = nowWallMs + durationMs
            val endsAtElapsedMs = SystemClock.elapsedRealtime() + durationMs
            val next = current.copy(
                waitingForPlayback = false,
                timerEndsAtWallClockMs = endsAtWallMs,
                timerEndsElapsedRealtimeMs = endsAtElapsedMs
            )
            NativePlaybackStateStore.clearCompletedTimerGeneration(appContext)
            NativePlaybackStateStore.saveTimerRuntimeState(appContext, next)
            val candidates = (
                NativePlaybackStateStore.loadTimerCandidateSessionIds(appContext) + sessionId
            ).distinct()
            NativePlaybackStateStore.storeTimerCandidateSessionIds(appContext, candidates)
            next
        } ?: return null
        scheduleAlarm(
            appContext,
            actionTimerExpired,
            timerRequestCode,
            triggerMs = updated.timerEndsElapsedRealtimeMs
                ?: elapsedTriggerFromWallClock(updated.timerEndsAtWallClockMs!!),
            generation = updated.generation
        )
        return updated
    }

    fun clearAllAsync(context: Context) {
        val appContext = context.applicationContext
        executeOnTimerExecutor {
            NativePlaybackStateStore.clearPausedSessionIds(appContext)
            NativePlaybackStateStore.clearTimerCandidateSessionIds(appContext)
            NativePlaybackStateStore.clearTimerRuntimeState(appContext)
            NativePlaybackStateStore.clearCompletedTimerGeneration(appContext)
            rescheduleFromStoredState(appContext)
        }
    }

    fun completeTimerStopAfterCurrentTracksAsync(context: Context, generation: Int?) {
        val appContext = context.applicationContext
        executeOnTimerExecutor {
            completeTimerStopAfterCurrentTracks(appContext, generation)
        }
    }

    fun completeTimerStopAfterCurrentTracks(context: Context, generation: Int?) {
        NativePlaybackStateStore.withTimerState {
            val runtimeState = NativePlaybackStateStore.loadTimerRuntimeState(context) ?: return
            if ((generation != null && runtimeState.generation != generation) ||
                runtimeState.timerEndsAtWallClockMs != null || runtimeState.waitingForPlayback ||
                runtimeState.autoResumeAtMs != null
            ) return
            if (runtimeState.autoResumeEnabled && runtimeState.pausedSessionIds.isNotEmpty()) {
                val nextState = runtimeState.copy(
                    stopAfterCurrentTrack = false,
                    autoResumeAtMs = nextClockTimeMillis(
                        nowWallClockMs = System.currentTimeMillis(),
                        hour = runtimeState.autoResumeHour,
                        minute = runtimeState.autoResumeMinute
                    )
                )
                NativePlaybackStateStore.saveTimerRuntimeState(context, nextState)
            } else {
                NativePlaybackStateStore.recordCompletedTimerGeneration(
                    context,
                    runtimeState.generation
                )
                NativePlaybackStateStore.clearTimerRuntimeState(context)
                NativePlaybackStateStore.clearPausedSessionIds(context)
                NativePlaybackStateStore.clearTimerCandidateSessionIds(context)
            }
        }
        rescheduleFromStoredState(context)
    }

    private fun currentTimerOccurrence(
        context: Context,
        action: String,
        expected: StoredPlaybackTimerRuntimeState?
    ): StoredPlaybackTimerRuntimeState? {
        val current = NativePlaybackStateStore.loadTimerRuntimeState(context) ?: return null
        if (expected == null || current.generation != expected.generation) return null
        val sameDeadline = when (action) {
            actionTimerExpired -> current.timerEndsAtWallClockMs == expected.timerEndsAtWallClockMs &&
                current.timerEndsElapsedRealtimeMs == expected.timerEndsElapsedRealtimeMs
            actionAutoResume -> current.autoResumeAtMs == expected.autoResumeAtMs
            else -> false
        }
        return current.takeIf {
            sameDeadline && isPlaybackTimerDue(action, it, SystemClock.elapsedRealtime(), System.currentTimeMillis())
        }
    }

    private fun executeTimerExpired(
        context: Context,
        service: NativePlaybackService,
        runtimeState: StoredPlaybackTimerRuntimeState?,
        complete: (String) -> Unit
    ) {
        val appContext = context.applicationContext
        val current = currentTimerOccurrence(appContext, actionTimerExpired, runtimeState)
        if (current == null) {
            complete(resultStale)
            return
        }
        fun finish(ids: List<String>, waitingForTrackEnd: Boolean) {
            executeOnTimerExecutor {
                val outcome = try {
                    finishTimerExpired(appContext, current, ids, waitingForTrackEnd)
                } catch (error: Exception) {
                    logWarn(appContext, "timer_expiry_failed", error)
                    resultFailed
                }
                mainHandler.post { complete(outcome) }
            }
        }
        val pauseResult = service.pausePlayingSessionsForTimer(current.generation, current.stopAfterCurrentTrack)
        if (pauseResult.sessionIds.isNotEmpty()) {
            finish(pauseResult.sessionIds, pauseResult.waitingForTrackEnd)
            return
        }
        executeOnTimerExecutor {
            val recovered = runCatching {
                NativePlaybackStateStore.loadActiveSessionRevisions(appContext)
            }.getOrElse { error ->
                logWarn(appContext, "timer_expiry_candidate_read_failed", error)
                emptyMap()
            }
            val fallbackCandidates = NativePlaybackStateStore.loadTimerCandidateSessionIds(appContext)
            mainHandler.post {
                val latest = currentTimerOccurrence(appContext, actionTimerExpired, current)
                if (latest == null) {
                    complete(resultStale)
                    return@post
                }
                val recheckPause = try {
                    // Sticky recovery may have started playback while the candidate read was queued.
                    NativePlaybackService.controller()
                        ?.pausePlayingSessionsForTimer(latest.generation, latest.stopAfterCurrentTrack)
                } catch (error: Exception) {
                    logWarn(appContext, "timer_expiry_failed", error)
                    complete(resultFailed)
                    return@post
                }
                val paused = recheckPause?.sessionIds.orEmpty()
                val waitingForTrackEnd = paused.isNotEmpty() && recheckPause?.waitingForTrackEnd == true
                val ids = paused.ifEmpty {
                    recovered.filter { (id, revision) ->
                        NativePlaybackStateStore.sessionRevision(id) == revision
                    }.keys.toList()
                }.ifEmpty { fallbackCandidates }
                finish(ids, waitingForTrackEnd)
            }
        }
    }

    private fun finishTimerExpired(
        context: Context,
        runtimeState: StoredPlaybackTimerRuntimeState,
        pausedSessionIds: List<String>,
        waitingForTrackEnd: Boolean = false
    ): String {
        val waitsForTrackEnd = NativePlaybackStateStore.withTimerState {
            val current = currentTimerOccurrence(context, actionTimerExpired, runtimeState) ?: return resultStale
            NativePlaybackStateStore.storePausedSessionIds(context, pausedSessionIds)
            logInfo(
                context,
                "timer_expired pausedSessionCount=${pausedSessionIds.size} " +
                    "autoResumeEnabled=${current.autoResumeEnabled}"
            )
            // For track-end pauses, schedule auto-resume once the last target finishes.
            NativePlaybackStateStore.saveTimerRuntimeState(context, current.copy(
                waitingForPlayback = false,
                timerEndsAtWallClockMs = null,
                timerEndsElapsedRealtimeMs = null,
                autoResumeAtMs = null,
                pausedSessionIds = pausedSessionIds
            ))
            waitingForTrackEnd && current.stopAfterCurrentTrack
        }
        rescheduleFromStoredState(context)
        if (!waitsForTrackEnd) {
            completeTimerStopAfterCurrentTracks(context, runtimeState.generation)
        }
        return resultExecuted
    }

    private fun executeAutoResume(
        context: Context,
        service: NativePlaybackService,
        runtimeState: StoredPlaybackTimerRuntimeState?,
        autoResumeAttempt: Int,
        complete: (String) -> Unit
    ) {
        val appContext = context.applicationContext
        val expected = currentTimerOccurrence(appContext, actionAutoResume, runtimeState)
        if (expected == null) {
            complete(resultStale)
            return
        }
        fun currentTargets(ids: List<String>, state: StoredPlaybackTimerRuntimeState): List<String> =
            if (expected.pausedSessionIds.isEmpty() && state.pausedSessionIds.isEmpty()) ids
            else ids.filter { it in state.pausedSessionIds }

        fun restoreAndResume(pausedSessionIds: List<String>) {
            if (currentTimerOccurrence(appContext, actionAutoResume, expected) == null) {
                complete(resultStale)
                return
            }
            service.commandPreparation.restoreSessionsForTimer(pausedSessionIds) { restored ->
                val valid = try {
                    restored.getOrThrow()
                } catch (error: Throwable) {
                    logWarn(appContext, "auto_resume_failed", error)
                    complete(resultFailed)
                    return@restoreSessionsForTimer
                }
                val current = currentTimerOccurrence(appContext, actionAutoResume, expected)
                if (!valid || current == null) {
                    complete(resultStale)
                    return@restoreSessionsForTimer
                }
                val deadline = checkNotNull(current.autoResumeAtMs)
                if (NativePlaybackStateStore.hasCompletedAutoResume(appContext, current.generation, deadline)) {
                    complete(resultStale)
                    return@restoreSessionsForTimer
                }
                val resumeIds = currentTargets(pausedSessionIds, current)
                val resumeResult = try {
                    resumeIds.takeIf { it.isNotEmpty() }?.let(service::resumeSessionsForTimer)
                } catch (error: Throwable) {
                    logWarn(appContext, "auto_resume_failed", error)
                    complete(resultFailed)
                    return@restoreSessionsForTimer
                }
                // Publish before yielding main so a concurrent alarm or Flutter request cannot replay it.
                if (resumeResult?.audioFocusDenied != true) {
                    NativePlaybackStateStore.recordCompletedAutoResume(appContext, current.generation, deadline)
                }
                executeOnTimerExecutor {
                    val outcome = try {
                        NativePlaybackStateStore.withTimerState {
                            val latest = currentTimerOccurrence(appContext, actionAutoResume, expected)
                            if (latest == null) {
                                resultStale
                            } else {
                                persistAutoResumeOutcome(
                                    context = appContext,
                                    runtimeState = latest,
                                    autoResumeAttempt = autoResumeAttempt,
                                    pausedSessionIds = currentTargets(resumeIds, latest),
                                    resumeResult = resumeResult
                                )
                                resultExecuted
                            }
                        }
                    } catch (error: Throwable) {
                        logWarn(appContext, "auto_resume_failed", error)
                        resultFailed
                    }
                    mainHandler.post { complete(outcome) }
                }
            }
        }
        val knownPausedIds = expected.pausedSessionIds
        if (knownPausedIds.isNotEmpty()) {
            restoreAndResume(knownPausedIds)
            return
        }
        executeOnTimerExecutor {
            val fallbackIds = NativePlaybackStateStore.loadPausedSessionIds(appContext)
                .ifEmpty { NativePlaybackStateStore.loadTimerCandidateSessionIds(appContext) }
            mainHandler.post { restoreAndResume(fallbackIds) }
        }
    }

    private fun persistAutoResumeOutcome(
        context: Context,
        runtimeState: StoredPlaybackTimerRuntimeState,
        autoResumeAttempt: Int,
        pausedSessionIds: List<String>,
        resumeResult: NativeTimerResumeResult?
    ) {
        if (resumeResult != null) {
            val resumedSessionIds = resumeResult.resumedSessionIds
            logInfo(
                context,
                "auto_resume requestedSessionCount=${pausedSessionIds.size} " +
                    "resumedSessionCount=${resumedSessionIds.size}"
            )
            if (resumeResult.audioFocusDenied && pausedSessionIds.isNotEmpty()) {
                val nextAttempt = nextPlaybackTimerAutoResumeAttempt(autoResumeAttempt)
                if (nextAttempt != null) {
                    val retryAtMs = System.currentTimeMillis() + autoResumeRetryDelayMs
                    NativePlaybackStateStore.storePausedSessionIds(context, pausedSessionIds)
                    NativePlaybackStateStore.saveTimerRuntimeState(context, runtimeState.copy(
                        autoResumeAtMs = retryAtMs,
                        pausedSessionIds = pausedSessionIds
                    ))
                    syncAutoResumeAlarm(context, retryAtMs, runtimeState.generation, nextAttempt)
                    logInfo(
                        context,
                        "auto_resume_focus_retry_scheduled attempt=$nextAttempt " +
                            "delayMs=$autoResumeRetryDelayMs"
                    )
                    return
                }

                NativePlaybackStateStore.storePausedSessionIds(context, pausedSessionIds)
                NativePlaybackStateStore.saveTimerRuntimeState(context, runtimeState.copy(
                    autoResumeEnabled = false,
                    autoResumeAtMs = null,
                    pausedSessionIds = pausedSessionIds
                ))
                cancelAlarm(context, actionAutoResume, autoResumeRequestCode)
                logInfo(
                    context,
                    "auto_resume_focus_retry_exhausted attempt=$autoResumeAttempt " +
                        "pausedSessionCount=${pausedSessionIds.size}"
                )
                return
            }
        } else {
            logInfo(context, "auto_resume_skip no_paused_sessions")
        }
        NativePlaybackStateStore.clearPausedSessionIds(context)
        NativePlaybackStateStore.clearTimerCandidateSessionIds(context)
        NativePlaybackStateStore.clearTimerRuntimeState(context)
        rescheduleFromStoredState(context)
    }

    private fun syncAutoResumeAlarm(
        context: Context,
        triggerMs: Long?,
        generation: Int,
        attempt: Int = 0
    ) {
        if (triggerMs == null) {
            cancelAlarm(context, actionAutoResume, autoResumeRequestCode)
        } else {
            scheduleAlarm(context, actionAutoResume, autoResumeRequestCode, triggerMs, generation, attempt)
        }
    }

    private fun scheduleAlarm(
        context: Context,
        action: String,
        requestCode: Int,
        triggerMs: Long,
        generation: Int,
        autoResumeAttempt: Int = 0
    ) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
            ?: return
        val pendingIntent = pendingIntent(
            context = context,
            action = action,
            requestCode = requestCode,
            generation = generation,
            autoResumeAttempt = autoResumeAttempt,
            flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val elapsed = action == actionTimerExpired
        val now = if (elapsed) SystemClock.elapsedRealtime() else System.currentTimeMillis()
        val safeTriggerAtMs = triggerMs.coerceAtLeast(now + 250L)
        val triggerRtcMs = if (elapsed) {
            System.currentTimeMillis() + (safeTriggerAtMs - SystemClock.elapsedRealtime())
        } else safeTriggerAtMs
        val event = if (elapsed) "schedule_elapsed_alarm" else "schedule_rtc_alarm"
        val trigger = if (elapsed) "triggerElapsed=$safeTriggerAtMs triggerRtc=$triggerRtcMs"
            else "triggerAt=$safeTriggerAtMs"
        try {
            logInfo(context, "$event action=$action $trigger generation=$generation")
            alarmManager.setAlarmClock(
                AlarmManager.AlarmClockInfo(triggerRtcMs, showTimerIntent(context)),
                pendingIntent
            )
        } catch (error: SecurityException) {
            logWarn(context, "${event}_exact_denied action=$action", error)
            alarmManager.setAndAllowWhileIdle(
                if (elapsed) AlarmManager.ELAPSED_REALTIME_WAKEUP else AlarmManager.RTC_WAKEUP,
                safeTriggerAtMs,
                pendingIntent
            )
        }
    }

    private fun cancelAlarm(
        context: Context,
        action: String,
        requestCode: Int
    ) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
            ?: return
        logInfo(context, "cancel_alarm action=$action requestCode=$requestCode")
        val pendingIntent = pendingIntent(
            context = context,
            action = action,
            requestCode = requestCode,
            flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        alarmManager.cancel(pendingIntent)
        pendingIntent.cancel()
    }

    private fun pendingIntent(
        context: Context,
        action: String,
        requestCode: Int,
        generation: Int = 0,
        autoResumeAttempt: Int = 0,
        flags: Int
    ): PendingIntent {
        val intent = Intent(context, PlaybackTimerAlarmReceiver::class.java).apply {
            this.action = action
            `package` = context.packageName
            addFlags(Intent.FLAG_RECEIVER_FOREGROUND)
            putExtra(extraGeneration, generation)
            putExtra(extraAutoResumeAttempt, autoResumeAttempt)
        }
        return PendingIntent.getBroadcast(context, requestCode, intent, flags)
    }

    private fun showTimerIntent(context: Context): PendingIntent = PendingIntent.getActivity(
        context,
        0,
        Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_IMMUTABLE
    )

    fun removePlaybackTargetAsync(
        context: Context,
        sessionId: String,
        expectedGeneration: Int? = null,
        completeTrackStopGeneration: Int? = null
    ) {
        if (sessionId.isBlank()) return
        val appContext = context.applicationContext
        executeOnTimerExecutor {
            val shouldCancelAutoResume = NativePlaybackStateStore.withTimerState {
                if (expectedGeneration != null &&
                    NativePlaybackStateStore.loadTimerRuntimeState(appContext)?.generation != expectedGeneration
                ) return@executeOnTimerExecutor
                onManualPlaybackStoppedLocked(appContext, sessionId)
            }
            if (shouldCancelAutoResume) {
                cancelAlarm(appContext, actionAutoResume, autoResumeRequestCode)
            }
            if (completeTrackStopGeneration != null) {
                completeTimerStopAfterCurrentTracks(appContext, completeTrackStopGeneration)
            }
        }
    }

    fun onManualPlaybackStopped(context: Context, sessionId: String) {
        if (onManualPlaybackStoppedLocked(context, sessionId)) {
            cancelAlarm(context, actionAutoResume, autoResumeRequestCode)
        }
    }

    private fun onManualPlaybackStoppedLocked(context: Context, sessionId: String): Boolean {
        // Explicit transport stops and terminal errors remove targets. Buffering and focus recovery do not.
        if (sessionId.isBlank()) return false
        NativePlaybackStateStore.removeTimerCandidateSessionId(context, sessionId)
        val pausedSessionIds = NativePlaybackStateStore.loadPausedSessionIds(context)
        var clearedTimerPause = false
        var shouldCancelAutoResume = false
        if (sessionId in pausedSessionIds) {
            clearedTimerPause = true
            val remainingPausedIds = pausedSessionIds.filterNot { it == sessionId }
            if (remainingPausedIds.isEmpty()) {
                NativePlaybackStateStore.clearPausedSessionIds(context)
            } else {
                NativePlaybackStateStore.storePausedSessionIds(context, remainingPausedIds)
            }
        }
        NativePlaybackStateStore.loadTimerRuntimeState(context)?.let { stored ->
            if (sessionId !in stored.pausedSessionIds) return@let
            clearedTimerPause = true
            val updated = stored.withoutSession(sessionId)
            if (updated.hasRuntime) {
                NativePlaybackStateStore.saveTimerRuntimeState(context, updated)
            } else {
                NativePlaybackStateStore.clearTimerRuntimeState(context)
            }
            if (updated.pausedSessionIds.isEmpty()) {
                shouldCancelAutoResume = true
            }
        }
        if (clearedTimerPause) {
            logInfo(context, "manual_playback_cleared_timer_pause sessionId=$sessionId")
        }
        return shouldCancelAutoResume
    }

    fun logInfo(context: Context, message: String) {
        AppFileLogger.info(context.applicationContext, logTag, message)
    }

    private fun logWarn(context: Context, message: String, error: Throwable) {
        AppFileLogger.warn(context.applicationContext, logTag, message, error)
    }

    private fun elapsedTriggerFromWallClock(triggerAtWallClockMs: Long): Long {
        val delayMs = (triggerAtWallClockMs - System.currentTimeMillis()).coerceAtLeast(0L)
        return SystemClock.elapsedRealtime() + delayMs
    }

    private fun nextClockTimeMillis(
        nowWallClockMs: Long,
        hour: Int,
        minute: Int
    ): Long {
        val calendar = Calendar.getInstance().apply {
            timeInMillis = nowWallClockMs
            set(Calendar.HOUR_OF_DAY, hour)
            set(Calendar.MINUTE, minute)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
            if (timeInMillis <= nowWallClockMs) {
                add(Calendar.DAY_OF_YEAR, 1)
            }
        }
        return calendar.timeInMillis
    }
}
