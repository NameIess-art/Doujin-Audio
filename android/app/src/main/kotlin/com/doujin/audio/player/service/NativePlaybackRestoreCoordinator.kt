package com.doujin.audio.player.service

import android.content.Context
import android.os.Handler
import com.doujin.audio.player.session.NativePlaybackStateStore
import com.doujin.audio.player.session.StoredNativePlaybackSession
import com.doujin.audio.player.session.StoredPlaybackBehavior
import java.util.concurrent.Executors

internal object PlaybackCancelledByAudioDeviceException : IllegalStateException(
    "Playback was cancelled because the audio device disconnected."
)

internal interface NativePlaybackRestoreEnvironment {
    fun loadSessions(sessionIds: Set<String>? = null, activeOnly: Boolean = false): List<StoredNativePlaybackSession>
    fun loadPlaybackBehavior(): StoredPlaybackBehavior? = null
    fun executeBackground(task: () -> Unit)
    fun postMain(task: () -> Unit)
    fun shutdown()
}

internal class AndroidNativePlaybackRestoreEnvironment(
    private val context: Context,
    private val mainHandler: Handler
) : NativePlaybackRestoreEnvironment {
    private val executor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "NativePlaybackRestore").apply { isDaemon = true }
    }

    override fun loadSessions(sessionIds: Set<String>?, activeOnly: Boolean): List<StoredNativePlaybackSession> =
        NativePlaybackStateStore.loadSessions(context, sessionIds, activeOnly)

    override fun loadPlaybackBehavior(): StoredPlaybackBehavior =
        NativePlaybackStateStore.loadPlaybackBehavior(context)

    override fun executeBackground(task: () -> Unit) = executor.execute(task)

    override fun postMain(task: () -> Unit) {
        mainHandler.post(task)
    }

    override fun shutdown() {
        executor.shutdownNow()
    }
}

internal class NativePlaybackRestoreCoordinator(
    private val environment: NativePlaybackRestoreEnvironment,
    private val restoreSessions: (
        List<StoredNativePlaybackSession>,
        (StoredNativePlaybackSession) -> Boolean,
        (String) -> Unit
    ) -> List<String>,
    private val startBootstrap: () -> NativePlaybackForegroundStartResult,
    private val resetRestoreState: () -> Unit,
    private val completeRestore: (List<String>) -> Unit,
    private val sessionExists: (String) -> Boolean,
    private val hasSessions: () -> Boolean,
    private val hasPlaybackToKeepAlive: () -> Boolean,
    private val hasPendingCommandDelivery: () -> Boolean,
    private val stopIdleService: (Int, String) -> Unit,
    private val onMissingSessionsRestored: (List<String>) -> Unit,
    private val resumeRestartSession: (String) -> Unit,
    private val logInfo: (String) -> Unit,
    private val logWarn: (String, Throwable) -> Unit = { message, error -> logInfo("$message error=$error") },
    private val prepareSessionsOnBackground: (List<StoredNativePlaybackSession>) -> Unit = {},
    private val discardPreparedSessions: (List<StoredNativePlaybackSession>) -> Unit = {},
    private val onPlaybackBehaviorLoaded: (StoredPlaybackBehavior) -> Unit = {}
) {
    private var generation = 0L
    private var latestAcceptedStartId = 0
    val latestStartId: Int get() = latestAcceptedStartId
    private var deferredIdleExit: DeferredIdleExit? = null
    private var excludedSessionIds: MutableSet<String>? = null
    private val missingRestoreGenerations = mutableMapOf<String, Long>()
    private val pendingCompletions = linkedMapOf<(Result<Boolean>) -> Unit, Map<String, Long>>()
    val isRestoring: Boolean get() = excludedSessionIds != null || pendingCompletions.isNotEmpty()

    fun acceptStart(startId: Int) {
        latestAcceptedStartId = startId
    }

    fun restoreAfterServiceRestart(startId: Int) {
        val requestedGeneration = ++generation
        excludedSessionIds = mutableSetOf()
        environment.executeBackground {
            var storedSessions = emptyList<StoredNativePlaybackSession>()
            var loadedBehavior: StoredPlaybackBehavior? = null
            val loaded = runCatching {
                loadedBehavior = environment.loadPlaybackBehavior()
                storedSessions = environment.loadSessions(activeOnly = true)
                prepareSessionsOnBackground(storedSessions)
            }
            environment.postMain {
                loadedBehavior?.let(onPlaybackBehaviorLoaded)
                if (requestedGeneration != generation) {
                    discardPreparedSessions(storedSessions)
                    return@postMain
                }
                loaded.exceptionOrNull()?.let { error ->
                    discardPreparedSessions(storedSessions)
                    excludedSessionIds = null
                    logWarn("sticky_restore_load_failed", error)
                    stopIdleServiceAfterRestoreIfEligible(requestedGeneration, startId, "sticky_restore_load_failed")
                    return@postMain
                }
                restoreOnMain(storedSessions, requestedGeneration, startId)
            }
        }
    }

    fun excludeSessionFromRestartRestore(sessionId: String) {
        excludedSessionIds?.add(sessionId)
        missingRestoreGenerations[sessionId] = (missingRestoreGenerations[sessionId] ?: 0L) + 1L
    }

    fun cancelRestartRestore() {
        generation += 1
        excludedSessionIds = null
        deferredIdleExit = null
        missingRestoreGenerations.keys.toList().forEach(::excludeSessionFromRestartRestore)
    }

    fun cancelPendingPlaybackStartsForDeviceDisconnect(): List<String> {
        val pending = pendingCompletions.toList()
        val cancelledIds = pending.flatMap { (_, requests) ->
            requests.filter { (id, version) -> missingRestoreGenerations[id] == version }.keys
        }
        cancelRestartRestore()
        pending.forEach { (finish, _) -> finish(Result.failure(PlaybackCancelledByAudioDeviceException)) }
        return cancelledIds
    }

    fun restoreMissingSessions(
        sessionIds: List<String>,
        existingSessionIds: Set<String>,
        onFailure: ((Throwable) -> Unit)? = null,
        complete: (Boolean) -> Unit = {}
    ) {
        val missingSessionIds = sessionIds.filterNot(existingSessionIds::contains).toSet()
        if (missingSessionIds.isEmpty()) { complete(true); return }
        val requestedGeneration = generation
        val requests = missingSessionIds.associateWith { sessionId ->
            ((missingRestoreGenerations[sessionId] ?: 0L) + 1L).also {
                missingRestoreGenerations[sessionId] = it
            }
        }
        lateinit var finish: (Result<Boolean>) -> Unit
        finish = { result ->
            if (pendingCompletions.remove(finish) != null) {
                result.fold(complete) { error ->
                    logWarn("missing_restore_failed", error)
                    if (onFailure != null) onFailure(error) else complete(false)
                }
            }
        }
        pendingCompletions[finish] = requests
        environment.executeBackground {
            var stored = emptyList<StoredNativePlaybackSession>()
            var loadedBehavior: StoredPlaybackBehavior? = null
            val loaded = runCatching {
                loadedBehavior = environment.loadPlaybackBehavior()
                stored = environment.loadSessions(sessionIds = requests.keys)
                prepareSessionsOnBackground(stored)
            }
            environment.postMain {
                loadedBehavior?.let(onPlaybackBehaviorLoaded)
                val restored = loaded.mapCatching {
                    val valid = stored.filter { session ->
                        requestedGeneration == generation &&
                        requests[session.sessionId] == missingRestoreGenerations[session.sessionId] &&
                            !sessionExists(session.sessionId)
                    }
                    restoreSessions(valid, { false }, {}).also(onMissingSessionsRestored)
                }
                discardPreparedSessions(stored)
                finish(restored.map {
                    requestedGeneration == generation && requests.all { (id, version) ->
                        missingRestoreGenerations[id] == version
                    }
                })
            }
        }
    }

    fun onPendingCommandDeliveriesSettled() {
        environment.postMain {
            if (hasPendingCommandDelivery()) return@postMain
            val pending = deferredIdleExit ?: return@postMain
            deferredIdleExit = null
            stopIdleServiceAfterRestoreIfEligible(
                pending.generation,
                pending.startId,
                pending.reason
            )
        }
    }

    fun shutdown() {
        cancelRestartRestore()
        pendingCompletions.keys.toList().forEach { it(Result.success(false)) }
        environment.shutdown()
    }

    private fun restoreOnMain(
        storedSessions: List<StoredNativePlaybackSession>,
        requestedGeneration: Long,
        startId: Int
    ) {
        if (storedSessions.isEmpty()) {
            excludedSessionIds = null
            logInfo("sticky_restore_skip no_active_sessions")
            stopIdleServiceAfterRestoreIfEligible(
                requestedGeneration,
                startId,
                "sticky_restore_empty"
            )
            return
        }
        logInfo("sticky_restore_begin sessionCount=${storedSessions.size}")
        if (!hasSessions()) {
            startBootstrap()
            resetRestoreState()
        }
        val restoredSessionIds = mutableListOf<String>()

        fun restoreNext(index: Int) {
            if (requestedGeneration != generation) {
                discardPreparedSessions(storedSessions)
                return
            }
            if (index >= storedSessions.size) {
                discardPreparedSessions(storedSessions)
                excludedSessionIds = null
                if (restoredSessionIds.isEmpty()) {
                    logInfo("sticky_restore_skip restore_failed")
                    stopIdleServiceAfterRestoreIfEligible(
                        requestedGeneration,
                        startId,
                        "sticky_restore_failed"
                    )
                    return
                }
                completeRestore(restoredSessionIds)
                logInfo(
                    "sticky_restore_complete restored=${restoredSessionIds.size} " +
                        "queueItems=${storedSessions.sumOf { it.queue.size }}"
                )
                return
            }
            val stored = storedSessions[index]
            // Live commands may have prepared or restored this session while disk I/O
            // or the previous main-thread restore step was pending.
            if (!sessionExists(stored.sessionId) &&
                excludedSessionIds?.contains(stored.sessionId) != true
            ) {
                restoredSessionIds += restoreSessions(listOf(stored), { false }) { sessionId ->
                    if (!stored.completed && (stored.playing || stored.playWhenReady)) {
                        resumeRestartSession(sessionId)
                    }
                }
            }
            environment.postMain { restoreNext(index + 1) }
        }
        restoreNext(0)
    }

    private fun stopIdleServiceAfterRestoreIfEligible(
        requestedGeneration: Long,
        startId: Int,
        reason: String
    ) {
        val decision = decideIdlePlaybackServiceStopAfterRestore(
            hasSessions = hasSessions(),
            hasPlaybackToKeepAlive = hasPlaybackToKeepAlive(),
            restoreGeneration = requestedGeneration,
            currentRestoreGeneration = generation,
            latestStartId = latestAcceptedStartId,
            hasPendingCommandDelivery = hasPendingCommandDelivery()
        )
        when (decision.action) {
            IdlePlaybackServiceStopAction.SKIP -> logInfo(
                "idle_exit_skip reason=$reason restoreStartId=$startId " +
                    "latestStartId=$latestAcceptedStartId"
            )
            IdlePlaybackServiceStopAction.DEFER -> {
                deferredIdleExit = DeferredIdleExit(
                    requestedGeneration,
                    decision.startId ?: latestAcceptedStartId,
                    reason
                )
                logInfo("idle_exit_defer reason=$reason pending_command_delivery=true")
            }
            IdlePlaybackServiceStopAction.STOP -> {
                deferredIdleExit = null
                generation += 1
                stopIdleService(decision.startId ?: latestAcceptedStartId, reason)
            }
        }
    }

    private data class DeferredIdleExit(
        val generation: Long,
        val startId: Int,
        val reason: String
    )
}
