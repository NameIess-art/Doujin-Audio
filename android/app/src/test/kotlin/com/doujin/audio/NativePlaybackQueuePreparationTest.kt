package com.doujin.audio

import com.doujin.audio.player.session.*
import org.junit.Assert.*
import org.junit.Test

class NativePlaybackQueuePreparationTest {
    @Test
    fun `artwork updates preserve snapshots and patch every duplicate without forcing media creation`() {
        val a = NativeMediaItemDescriptor("/a", "file:///a", "A", null, null)
        val b = a.copy(path = "/b")
        val queue = NativePlaybackQueue(listOf(a, b, a))
        assertSame(queue, queue.withUpdatedArtwork("/a", null))
        val previous = queue.storedItems
        val changed = queue.withUpdatedArtwork("/a", "file:///art")
        assertSame(changed, changed.withUpdatedArtwork("/a", "file:///art"))
        assertEquals(listOf("file:///art", null, "file:///art"), changed.storedItems.map { it.artUri })
        assertSame(previous[1], changed.storedItems[1])
        assertSame(b, changed.descriptors[1])
        assertNull(previous.first().artUri)
        assertNull(queue.descriptors.last().artUri)
    }

    @Test
    fun `a single deletion in ten thousand entries requires an empty one-item replacement`() {
        val queue = List(10_000) { index ->
            NativeMediaItemDescriptor("/$index", "file:///$index", "Track $index", null, null)
        }
        val edited = queue.take(5000) + queue.drop(5001)

        assertEquals(
            NativePlaybackQueueEdit.Replace(start = 5000, previousEnd = 5001, nextEnd = 5000),
            planNativePlaybackQueueEdit(queue, edited)
        )
        assertNull(planNativePlaybackQueueEdit(queue, queue.toList()))
    }

    @Test
    fun `a drag keeps duplicate items while metadata changes remain replaceable`() {
        val a = NativeMediaItemDescriptor("/a", "file:///a", "A", null, null)
        val b = a.copy(path = "/b")
        val c = a.copy(path = "/c")
        val d = a.copy(path = "/d")
        val queue = listOf(a, b, c, b, d)

        assertEquals(
            NativePlaybackQueueEdit.Move(from = 2, to = 4),
            planNativePlaybackQueueEdit(queue, listOf(a, b, b, d, c))
        )
        assertEquals(
            NativePlaybackQueueEdit.Move(from = 4, to = 1),
            planNativePlaybackQueueEdit(queue, listOf(a, d, b, c, b))
        )
        assertEquals(
            NativePlaybackQueueEdit.Replace(start = 2, previousEnd = 3, nextEnd = 3),
            planNativePlaybackQueueEdit(queue, listOf(a, b, c.copy(title = "Changed"), b, d))
        )
    }

    @Test
    fun `a newer queue supersedes only its own session while another session completes`() {
        val environment = FakeQueueEnvironment()
        val preparation = NativePlaybackQueuePreparation(environment)
        val results = mutableMapOf<String, Boolean>()
        preparation.prepare("a", emptyList(), { true }) { results["a-old"] = it.isSuccess }
        preparation.prepare("b", emptyList(), { true }) { results["b"] = it.isSuccess }
        preparation.prepare("a", emptyList(), { true }) { results["a-new"] = it.isSuccess }
        assertEquals(mapOf("a-old" to false), results)
        environment.runAll()
        assertEquals(mapOf("a-old" to false, "b" to true, "a-new" to true), results)
    }

    @Test
    fun `a removed or replaced session cannot apply a prepared queue`() {
        val environment = FakeQueueEnvironment()
        val preparation = NativePlaybackQueuePreparation(environment)
        var current = true
        var accepted: Boolean? = null
        preparation.prepare("a", emptyList(), { current }) { accepted = it.isSuccess }
        current = false
        environment.runAll()
        assertEquals(false, accepted)
    }

    @Test
    fun `pause invalidates pending autoplay preparation`() {
        val environment = FakeQueueEnvironment()
        val preparation = NativePlaybackQueuePreparation(environment)
        var accepted: Boolean? = null
        preparation.prepare("a", emptyList(), { true }) { accepted = it.isSuccess }
        preparation.cancel("a")
        environment.runAll()
        assertEquals(false, accepted)
    }

    @Test
    fun `device disconnect cancels playback preparation while retaining queue edits`() {
        val environment = FakeQueueEnvironment()
        val preparation = NativePlaybackQueuePreparation(environment)
        var playbackError: Throwable? = null
        var queueEditCompleted = false
        preparation.prepare(
            "playback",
            emptyList(),
            { true },
            kind = NativePlaybackQueuePreparation.RequestKind.PLAYBACK_PREPARATION
        ) { result -> playbackError = result.exceptionOrNull() }
        preparation.prepare("edit", emptyList(), { true }) { queueEditCompleted = it.isSuccess }

        assertEquals(listOf("playback"), preparation.cancelPlaybackPreparations())
        assertTrue(preparation.cancelPlaybackPreparations().isEmpty())
        environment.runAll()

        assertSame(PlaybackPreparationCancelledException, playbackError)
        assertTrue(queueEditCompleted)
    }
}

private class FakeQueueEnvironment : NativePlaybackQueuePreparationEnvironment {
    private val background = ArrayDeque<() -> Unit>()
    private val main = ArrayDeque<() -> Unit>()
    override fun execute(task: () -> Unit) { background += task }
    override fun postMain(task: () -> Unit) { main += task }
    override fun shutdown() { background.clear() }
    fun runAll() {
        while (background.isNotEmpty()) background.removeFirst().invoke()
        while (main.isNotEmpty()) main.removeFirst().invoke()
    }
}
