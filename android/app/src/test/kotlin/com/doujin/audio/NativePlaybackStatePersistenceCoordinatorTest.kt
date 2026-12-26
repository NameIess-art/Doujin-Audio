package com.doujin.audio

import com.doujin.audio.player.session.NativePlaybackStatePersistenceCoordinator
import com.doujin.audio.player.session.NativePlaybackStatePersistenceEnvironment
import com.doujin.audio.player.session.StoredNativePlaybackProgress
import com.doujin.audio.player.session.StoredNativePlaybackSession
import com.doujin.audio.player.session.withProgressOverlay
import com.doujin.audio.player.session.NativePlaybackStateStore
import com.doujin.audio.player.session.NativePlaybackSession
import com.doujin.audio.player.session.NativePlaybackSessionManager
import com.doujin.audio.player.session.NativeMediaItemDescriptor
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NativePlaybackStatePersistenceCoordinatorTest {
    @Test
    fun `shutdown flushes latest snapshot while debounce is pending`() {
        val environment = FakeStatePersistenceEnvironment()
        var snapshots = listOf(storedSession(positionMs = 120L))
        val coordinator = coordinator(environment, storedSessions = { snapshots })

        coordinator.ensureTicker()
        coordinator.schedulePersist()
        snapshots = listOf(storedSession(positionMs = 840L))
        coordinator.shutdown()
        environment.runBackgroundTasks()

        assertEquals(listOf(snapshots), environment.savedSessions)
        assertTrue(environment.delayedTasks.isEmpty())
        assertTrue(environment.shutdownCalled)
    }

    @Test
    fun `shutdown captures latest snapshot without pending debounce`() {
        val environment = FakeStatePersistenceEnvironment()
        val snapshots = listOf(storedSession(positionMs = 1_240L))
        val coordinator = coordinator(environment, storedSessions = { snapshots })

        coordinator.shutdown()
        environment.runBackgroundTasks()

        assertEquals(listOf(snapshots), environment.savedSessions)
    }

    @Test
    fun `shutdown generation supersedes an older queued snapshot`() {
        val environment = FakeStatePersistenceEnvironment()
        var snapshots = listOf(storedSession(positionMs = 120L))
        val coordinator = coordinator(environment, storedSessions = { snapshots })

        coordinator.persistNow()
        snapshots = listOf(storedSession(positionMs = 2_400L))
        coordinator.shutdown()
        environment.runBackgroundTasks()

        assertEquals(listOf(snapshots), environment.savedSessions)
    }

    @Test
    fun `shutdown without runtime sessions preserves cold recovery definitions`() {
        val environment = FakeStatePersistenceEnvironment()
        val coordinator = coordinator(
            environment,
            hasSessions = { false },
            storedSessions = { error("No snapshots should be captured") }
        )

        coordinator.shutdown()
        environment.runBackgroundTasks()

        assertEquals(0, environment.clearCount)
        assertTrue(environment.savedSessions.isEmpty())
    }

    @Test
    fun `ticker runs only while playback is active and flushes when playback pauses`() {
        val environment = FakeStatePersistenceEnvironment()
        var active = false
        var snapshots = listOf(storedSession(positionMs = 120L))
        val coordinator = coordinator(
            environment,
            hasActivePlayback = { active },
            storedSessions = { snapshots }
        )

        coordinator.ensureTicker()
        assertTrue(environment.delayedTasks.isEmpty())

        active = true
        coordinator.onPlaybackActivityChanged()
        assertEquals(listOf(10_000L), environment.delayedTasks.values.toList())

        snapshots = listOf(storedSession(positionMs = 840L))
        active = false
        coordinator.onPlaybackActivityChanged()
        environment.runBackgroundTasks()

        assertTrue(environment.delayedTasks.isEmpty())
        assertEquals(listOf(snapshots), environment.savedSessions)
    }

    @Test
    fun `identical snapshots are not written repeatedly`() {
        val environment = FakeStatePersistenceEnvironment()
        val snapshots = listOf(storedSession(positionMs = 1_240L))
        val coordinator = coordinator(environment, storedSessions = { snapshots })

        coordinator.persistNow()
        coordinator.persistNow()
        environment.runBackgroundTasks()

        assertEquals(listOf(snapshots), environment.savedSessions)
    }

    @Test
    fun `position only changes write the small progress payload not the whole queue`() {
        val environment = FakeStatePersistenceEnvironment()
        var snapshots = listOf(storedSession(positionMs = 1_000L))
        val coordinator = coordinator(environment, storedSessions = { snapshots })

        coordinator.persistNow()
        environment.runBackgroundTasks()
        snapshots = listOf(storedSession(positionMs = 6_000L))
        coordinator.persistNow()
        environment.runBackgroundTasks()
        snapshots = listOf(storedSession(positionMs = 11_000L))
        coordinator.persistNow()
        environment.runBackgroundTasks()

        // One structural write, then progress-only writes.
        assertEquals(1, environment.savedSessions.size)
        assertEquals(
            listOf(6_000L, 11_000L),
            environment.savedProgress.map { it.single().positionMs }
        )
    }

    @Test
    fun `twelve hours of screen off checkpoints write progress at most once per minute`() {
        val hourMs = 60 * 60 * 1000L
        val minuteMs = 60_000L
        val environment = FakeStatePersistenceEnvironment()
        var elapsedMs = 0L
        val coordinator = NativePlaybackStatePersistenceCoordinator(
            environment = environment,
            intervalMs = 15_000L,
            debounceMs = 800L,
            hasSessions = { true },
            hasActivePlayback = { true },
            storedSessions = { listOf(storedSession(elapsedMs).copy(playing = true, playWhenReady = true)) },
            screenOffIntervalMs = minuteMs,
            isScreenInteractive = { false }
        )
        coordinator.persistNow()
        environment.runBackgroundTasks()
        coordinator.ensureTicker()

        while (elapsedMs < 12 * hourMs) {
            val (checkpoint, delayMs) = environment.delayedTasks.entries.single()
            assertEquals(minuteMs, delayMs)
            elapsedMs += delayMs
            environment.delayedTasks.remove(checkpoint)
            checkpoint.run()
            environment.runBackgroundTasks()
        }

        assertEquals(1, environment.savedSessions.size)
        assertEquals(720, environment.savedProgress.size)
        assertEquals(12 * hourMs, environment.storedDefinitions.single().positionMs)
    }

    @Test
    fun `progress overlay wins over the structural snapshot on restore`() {
        val stored = storedSession(positionMs = 1_000L)

        val merged = stored.withProgressOverlay(
            StoredNativePlaybackProgress(
                sessionId = "session-1",
                positionMs = 3_600_000L,
                playing = true,
                playWhenReady = true
            )
        )

        assertEquals(3_600_000L, merged.positionMs)
        assertEquals(true, merged.playing)
        assertEquals(true, merged.playWhenReady)
        // Everything structural is untouched.
        assertEquals(stored.queue, merged.queue)
        assertEquals(stored.speed, merged.speed)
    }

    @Test
    fun `progress overlay is ignored without a match and clamps negatives`() {
        val stored = storedSession(positionMs = 1_000L)

        assertEquals(stored, stored.withProgressOverlay(null))
        assertEquals(
            stored,
            stored.withProgressOverlay(
                StoredNativePlaybackProgress("other", 9_000L, true, true)
            )
        )
        assertEquals(
            0L,
            stored.withProgressOverlay(
                StoredNativePlaybackProgress("session-1", -5L, false, false)
            ).positionMs
        )
    }

    @Test
    fun `second persistNow supersedes queued structure without degrading to progress only`() {
        val environment = FakeStatePersistenceEnvironment()
        var snapshots = listOf(storedSession(positionMs = 1_000L))
        val coordinator = coordinator(environment, storedSessions = { snapshots })

        // Structural write still queued on the storage thread.
        coordinator.persistNow()
        snapshots = listOf(storedSession(positionMs = 6_000L))
        coordinator.persistNow()
        environment.runBackgroundTasks()

        // Must not degrade to a progress-only write, or the queue would never
        // reach disk: the first structural write is dropped as superseded.
        assertEquals(0, environment.savedProgress.size)
        assertEquals(listOf(6_000L), environment.savedSessions.map { it.single().positionMs })
    }

    @Test
    fun `scalar metadata changes update metadata only while queue changes write full snapshot`() {
        val environment = FakeStatePersistenceEnvironment()
        var snapshots = listOf(storedSession(positionMs = 1_000L))
        val coordinator = coordinator(environment, storedSessions = { snapshots })

        coordinator.persistNow()
        environment.runBackgroundTasks()
        snapshots = listOf(storedSession(positionMs = 2_000L, speed = 1.5f))
        coordinator.persistNow()
        environment.runBackgroundTasks()

        assertEquals(1, environment.savedSessions.size)
        assertEquals(1, environment.savedMetadata.size)
        assertEquals(1.5f, environment.storedDefinitions.single().speed)
        assertEquals(0, environment.savedProgress.size)

        val nextQueue = listOf(
            com.doujin.audio.player.session.StoredNativePlaybackQueueItem(
                path = "/music/track2.mp3",
                uri = "file:///music/track2.mp3",
                title = "Track 2",
                subtitle = null,
                artUri = null
            )
        )
        snapshots = listOf(storedSession(positionMs = 0L, speed = 1.5f).copy(queue = nextQueue))
        coordinator.persistNow()
        environment.runBackgroundTasks()

        assertEquals(2, environment.savedSessions.size)
        assertEquals(1, environment.savedMetadata.size)
    }

    @Test
    fun `persistSession uses progress only write when structure was already persisted`() {
        val environment = FakeStatePersistenceEnvironment()
        val initial = storedSession(positionMs = 1_000L).copy(playing = true, playWhenReady = true)
        val coordinator = coordinator(environment, storedSessions = { listOf(initial) })

        coordinator.persistNow()
        environment.runBackgroundTasks()
        assertEquals(1, environment.savedSessions.size)

        val paused = initial.copy(positionMs = 4_500L, playing = false, playWhenReady = false)
        coordinator.persistSession(paused, NativePlaybackStateStore.sessionRevision(initial.sessionId))
        environment.runBackgroundTasks()

        assertEquals(1, environment.savedSessions.size)
        assertEquals(0, environment.savedMetadata.size)
        assertEquals(1, environment.savedProgress.size)
        assertEquals(4_500L, environment.storedDefinitions.single().positionMs)
        assertEquals(false, environment.storedDefinitions.single().playing)
    }

    @Test
    fun `retired paused runtime publishes final position then leaves only the other runtime`() {
        val environment = FakeStatePersistenceEnvironment()
        val manager = NativePlaybackSessionManager { id -> NativePlaybackSession(id,
            createPlayer = { _, _ -> error("Cold sessions must not create a player") },
            logWarn = { _, _, _ -> }, elapsedRealtimeMs = { 1L }) }
        val paused = manager.getOrCreate("paused")
        val descriptor = NativeMediaItemDescriptor("/a.mp3", "file:///a.mp3", "A", null, null)
        paused.configure(descriptor, listOf(descriptor), 0, 22_000L, 1f, 1f,
            false, false, false, autoPlay = false, deferPlayerCreation = true)
        manager.getOrCreate("other")
        val coordinator = coordinator(environment, storedSessions = { manager.storedSnapshots(emptySet()) })
        val published = mutableListOf<Map<String, Any?>>()

        val response = manager.releaseIdleSession(paused, coordinator) { published += it.snapshot() }
        coordinator.persistNow()
        environment.runBackgroundTasks()

        assertEquals("idle", response["processingState"])
        assertEquals(22_000L, response["positionMs"])
        assertEquals(listOf(response), published)
        assertEquals(setOf("other"), manager.sessionIds)
        assertEquals(setOf("paused", "other"), environment.storedDefinitions.map { it.sessionId }.toSet())
        assertEquals(22_000L, environment.storedDefinitions.first { it.sessionId == "paused" }.positionMs)
    }

    @Test
    fun `writing B runtime keeps the exact paused A definition`() {
        val environment = FakeStatePersistenceEnvironment()
        val paused = storedSession(22_000L).copy(sessionId = "A", speed = 1.5f)
        environment.storedDefinitions = listOf(paused)
        val active = storedSession(9_000L).copy(sessionId = "B", playing = true, playWhenReady = true)
        val coordinator = coordinator(environment, storedSessions = { listOf(active) })

        coordinator.persistNow()
        environment.runBackgroundTasks()

        assertTrue(environment.storedDefinitions.first { it.sessionId == "A" } === paused)
        assertEquals(listOf("B"), environment.savedSessions.single().map { it.sessionId })
    }

    @Test
    fun `natural completion publishes completion once and retires runtime without retaining play intent`() {
        val environment = FakeStatePersistenceEnvironment()
        val manager = NativePlaybackSessionManager { id -> NativePlaybackSession(id,
            createPlayer = { _, _ -> error("Completed session must not allocate a player") },
            logWarn = { _, _, _ -> }, elapsedRealtimeMs = { 1L }) }
        val completed = manager.getOrCreate("completed")
        val descriptor = NativeMediaItemDescriptor("/a.mp3", "file:///a.mp3", "A", null, null)
        completed.configure(descriptor, listOf(descriptor), 0, 22_000L, 1f, 1f,
            false, false, false, autoPlay = false, deferPlayerCreation = true)
        completed.lastPlaybackState = "completed"
        completed.lastPlayWhenReady = true // Media3 may retain this after STATE_ENDED.
        completed.snapshot()
        manager.updateProgressSession(completed.sessionId)
        assertTrue(manager.progressAnchors().isEmpty())
        val coordinator = coordinator(environment, storedSessions = { manager.storedSnapshots(emptySet()) })
        val published = mutableListOf<Map<String, Any?>>()

        val response = manager.releaseIdleSession(completed, coordinator, "completed") { published += it.snapshot() }
        environment.runBackgroundTasks()

        assertEquals(listOf(response), published)
        assertEquals("completed", response["processingState"])
        assertEquals(false, response["playWhenReady"])
        assertEquals(false, response["playing"])
        assertEquals(22_000L, response["positionMs"])
        assertTrue(manager.isEmpty)
        assertTrue(manager.progressAnchors().isEmpty())
        assertEquals(false, environment.storedDefinitions.single().playWhenReady)
        assertEquals(true, environment.storedDefinitions.single().completed)
        assertEquals(22_000L, environment.storedDefinitions.single().positionMs)
    }

    @Test
    fun `late retired write cannot override newer cold selection or resurrect a removed definition`() {
        val environment = FakeStatePersistenceEnvironment(filterRevisions = true)
        val old = storedSession(1_000L).copy(sessionId = "retired-race")
        val coordinator = coordinator(environment, storedSessions = { emptyList() })
        val oldRevision = NativePlaybackStateStore.sessionRevision(old.sessionId)
        coordinator.persistSession(old, oldRevision)
        val newer = old.copy(path = "/new.mp3", uri = "file:///new.mp3", positionMs = 22_000L)
        NativePlaybackStateStore.invalidateSession(old.sessionId)
        environment.storedDefinitions = listOf(newer)
        environment.runBackgroundTasks()
        assertEquals(listOf(newer), environment.storedDefinitions)
        assertTrue(environment.savedSessions.isEmpty())

        coordinator.persistSession(old, NativePlaybackStateStore.sessionRevision(old.sessionId))
        coordinator.removeSession(old.sessionId)
        environment.runBackgroundTasks()
        assertTrue(environment.storedDefinitions.isEmpty())
        assertTrue(environment.savedSessions.isEmpty())
    }

    @Test
    fun `new prepare version rejects old runtime progress while B still persists`() {
        val environment = FakeStatePersistenceEnvironment(filterRevisions = true)
        val a = storedSession(5_000L).copy(sessionId = "progress-race-A")
        val b = a.copy(sessionId = "progress-race-B")
        val revisions = listOf(a, b).associate { it.sessionId to NativePlaybackStateStore.sessionRevision(it.sessionId) }
        var snapshots = listOf(a, b)
        val coordinator = NativePlaybackStatePersistenceCoordinator(environment, 10_000L, 800L,
            { true }, { true }, { snapshots }, { revisions })
        coordinator.persistNow()
        environment.runBackgroundTasks()
        snapshots = listOf(a.copy(positionMs = 6_000L), b.copy(positionMs = 7_000L))
        coordinator.persistNow()
        NativePlaybackStateStore.invalidateSession(a.sessionId)
        environment.runBackgroundTasks()

        assertEquals(listOf(b.sessionId), environment.savedProgress.single().map { it.sessionId })
        assertEquals(5_000L, environment.storedDefinitions.first { it.sessionId == a.sessionId }.positionMs)
        assertEquals(7_000L, environment.storedDefinitions.first { it.sessionId == b.sessionId }.positionMs)
    }

    @Test
    fun `persistSession replaces only its row in a queued batch and preserves other progress`() {
        val environment = FakeStatePersistenceEnvironment(filterRevisions = true)
        val a = storedSession(100L).copy(sessionId = "batch-save-A")
        val b = storedSession(200L).copy(sessionId = "batch-save-B")
        val retired = b.copy(positionMs = 900L, speed = 1.5f)
        var snapshots = listOf(a, b)
        val coordinator = coordinator(environment, storedSessions = { snapshots })

        coordinator.persistNow()
        coordinator.persistSession(retired, NativePlaybackStateStore.sessionRevision(b.sessionId))
        environment.runBackgroundTasks()

        assertEquals(listOf(listOf(a), listOf(retired)), environment.savedSessions)
        assertEquals(listOf(a, retired), environment.storedDefinitions)

        snapshots = listOf(a.copy(positionMs = 300L), b)
        coordinator.persistNow()
        environment.runBackgroundTasks()
        assertEquals(a.sessionId, environment.savedProgress.single().single().sessionId)
        assertEquals(snapshots, environment.storedDefinitions)
    }

    @Test
    fun `removeSession withdraws only its row from a queued batch`() {
        val environment = FakeStatePersistenceEnvironment()
        val a = storedSession(100L).copy(sessionId = "batch-remove-A")
        val b = storedSession(200L).copy(sessionId = "batch-remove-B")
        environment.storedDefinitions = listOf(b)
        val coordinator = coordinator(environment, storedSessions = { listOf(a, b) })

        coordinator.persistNow()
        coordinator.removeSession(b.sessionId)
        environment.runBackgroundTasks()

        assertEquals(listOf(listOf(a)), environment.savedSessions)
        assertEquals(listOf(a), environment.storedDefinitions)
    }

    @Test
    fun `clear cancels queued batch and retired write before a new snapshot`() {
        val environment = FakeStatePersistenceEnvironment()
        val a = storedSession(100L).copy(sessionId = "batch-clear-A")
        val b = storedSession(200L).copy(sessionId = "batch-clear-B")
        val coordinator = coordinator(environment, storedSessions = { listOf(a, b) })

        coordinator.persistNow()
        coordinator.persistSession(b, NativePlaybackStateStore.sessionRevision(b.sessionId))
        coordinator.clearSessions()
        environment.runBackgroundTasks()

        assertEquals(1, environment.clearCount)
        assertTrue(environment.savedSessions.isEmpty())
        assertTrue(environment.storedDefinitions.isEmpty())

        coordinator.persistNow()
        environment.runBackgroundTasks()
        assertEquals(listOf(listOf(a, b)), environment.savedSessions)
    }

    @Test
    fun `full snapshot restores the original queue after a queued single session replacement`() {
        val environment = FakeStatePersistenceEnvironment()
        val a = storedSession(100L).copy(sessionId = "batch-restore-A")
        val replacement = a.copy(queue = listOf(
            com.doujin.audio.player.session.StoredNativePlaybackQueueItem(
                path = "/other.mp3", uri = "file:///other.mp3", title = "Other",
                subtitle = null, artUri = null
            )
        ))
        val coordinator = coordinator(environment, storedSessions = { listOf(a) })
        coordinator.persistNow()
        environment.runBackgroundTasks()

        coordinator.persistSession(replacement, NativePlaybackStateStore.sessionRevision(a.sessionId))
        coordinator.persistNow()
        environment.runBackgroundTasks()

        assertEquals(listOf(a, replacement, a), environment.savedSessions.flatten())
        assertEquals(listOf(a), environment.storedDefinitions)
    }

    @Test
    fun `single session operations supersede the same session in queued persistNow`() {
        val environment = FakeStatePersistenceEnvironment()
        val a = storedSession(1_000L).copy(sessionId = "gen-A")
        val coordinator = coordinator(environment, storedSessions = { listOf(a) })

        // Queued persistNow must be skipped once removeSession runs before background drains.
        coordinator.persistNow()
        coordinator.removeSession(a.sessionId)
        environment.runBackgroundTasks()
        assertTrue(environment.savedSessions.isEmpty())

        // Queued persistNow must also be skipped once persistSession supersedes it.
        val retired = a.copy(positionMs = 9_000L)
        coordinator.persistNow()
        coordinator.persistSession(retired, NativePlaybackStateStore.sessionRevision(a.sessionId))
        environment.runBackgroundTasks()
        assertEquals(listOf(listOf(retired)), environment.savedSessions)
    }

    @Test
    fun `idle shutdown callback runs on main only after queued persistence writes`() {
        val environment = FakeStatePersistenceEnvironment()
        val snapshots = listOf(storedSession(100L))
        val coordinator = coordinator(environment, storedSessions = { snapshots })
        var readyToStop = false

        coordinator.flush { readyToStop = true }

        assertFalse(readyToStop)
        assertTrue(environment.savedSessions.isEmpty())
        assertTrue(environment.awaitTimeouts.isEmpty())
        environment.runBackgroundTasks()
        assertEquals(listOf(snapshots), environment.savedSessions)
        assertFalse(readyToStop)
        environment.delayedTasks.keys.single().run()
        assertTrue(readyToStop)
    }

    private fun coordinator(
        environment: FakeStatePersistenceEnvironment,
        hasSessions: () -> Boolean = { true },
        hasActivePlayback: () -> Boolean = { true },
        storedSessions: () -> List<StoredNativePlaybackSession>
    ) = NativePlaybackStatePersistenceCoordinator(
        environment = environment,
        intervalMs = 10_000L,
        debounceMs = 800L,
        hasSessions = hasSessions,
        hasActivePlayback = hasActivePlayback,
        storedSessions = storedSessions
    )
}

private class FakeStatePersistenceEnvironment(private val filterRevisions: Boolean = false) : NativePlaybackStatePersistenceEnvironment {
    val delayedTasks = linkedMapOf<Runnable, Long>()
    val backgroundTasks = mutableListOf<() -> Unit>()
    val savedSessions = mutableListOf<List<StoredNativePlaybackSession>>()
    val savedMetadata = mutableListOf<List<StoredNativePlaybackSession>>()
    val savedProgress = mutableListOf<List<StoredNativePlaybackProgress>>()
    var clearCount = 0
    var shutdownCalled = false
    val awaitTimeouts = mutableListOf<Long>()
    var storedDefinitions = emptyList<StoredNativePlaybackSession>()

    override fun postDelayed(runnable: Runnable, delayMs: Long) {
        delayedTasks[runnable] = delayMs
    }

    override fun removeCallbacks(runnable: Runnable) {
        delayedTasks.remove(runnable)
    }

    override fun execute(task: () -> Unit) {
        backgroundTasks += task
    }

    override fun saveSessions(sessions: List<StoredNativePlaybackSession>, revisions: Map<String, Long>) {
        val accepted = sessions.filter { !filterRevisions || revisions[it.sessionId] == NativePlaybackStateStore.sessionRevision(it.sessionId) }
        if (accepted.isEmpty()) return
        savedSessions += accepted
        storedDefinitions = (storedDefinitions + accepted).associateBy { it.sessionId }.values.toList()
    }

    override fun saveSessionMetadata(sessions: List<StoredNativePlaybackSession>, revisions: Map<String, Long>) {
        val accepted = sessions.filter { !filterRevisions || revisions[it.sessionId] == NativePlaybackStateStore.sessionRevision(it.sessionId) }
        if (accepted.isEmpty()) return
        savedMetadata += accepted
        storedDefinitions = (storedDefinitions + accepted).associateBy { it.sessionId }.values.toList()
    }

    override fun saveSessionProgress(progress: List<StoredNativePlaybackProgress>, revisions: Map<String, Long>) {
        val accepted = progress.filter { !filterRevisions || revisions[it.sessionId] == NativePlaybackStateStore.sessionRevision(it.sessionId) }
        if (accepted.isEmpty()) return
        savedProgress += accepted
        storedDefinitions = storedDefinitions.map { stored -> stored.withProgressOverlay(accepted.firstOrNull { it.sessionId == stored.sessionId }) }
    }

    override fun removeSession(sessionId: String, revision: Long) {
        if (!filterRevisions || revision == NativePlaybackStateStore.sessionRevision(sessionId))
            storedDefinitions = storedDefinitions.filterNot { it.sessionId == sessionId }
    }

    override fun clearSessions(revision: Long) {
        clearCount += 1
        storedDefinitions = storedDefinitions.filter { NativePlaybackStateStore.sessionRevision(it.sessionId) > revision }
    }

    override fun shutdown() {
        shutdownCalled = true
    }

    override fun awaitTermination(timeoutMs: Long): Boolean {
        awaitTimeouts += timeoutMs
        return true
    }

    fun runBackgroundTasks() {
        while (backgroundTasks.isNotEmpty()) {
            backgroundTasks.removeAt(0).invoke()
        }
    }
}

private fun storedSession(
    positionMs: Long,
    speed: Float = 1f
) = StoredNativePlaybackSession(
    sessionId = "session-1",
    uri = "file:///music/track.mp3",
    path = "/music/track.mp3",
    title = "Track",
    subtitle = null,
    artUri = null,
    positionMs = positionMs,
    volume = 1f,
    speed = speed,
    skipSilenceEnabled = false,
    noiseReductionEnabled = false,
    eqEnabled = false,
    eqPresetId = null,
    eqBandLevels = emptyMap(),
    volumeNormalizationEnabled = false,
    panning = 0f,
    repeatOne = false,
    repeatAll = false,
    shuffleModeEnabled = false,
    queueStartIndex = 0,
    queue = emptyList(),
    channelSwapEnabled = false,
    playing = false,
    playWhenReady = false
)
