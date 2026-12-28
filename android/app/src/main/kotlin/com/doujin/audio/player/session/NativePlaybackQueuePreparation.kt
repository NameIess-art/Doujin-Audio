@file:androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])

package com.doujin.audio.player.session

import android.os.Handler
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import com.doujin.audio.player.common.nativePlaybackWakeModeForUris
import com.doujin.audio.player.common.NativePrepareSessionArguments
import com.doujin.audio.player.common.NativeRepeatOneArguments
import com.doujin.audio.player.common.NativeUpdateQueueArguments
import java.util.concurrent.Executors

internal sealed interface NativePlaybackQueueEdit {
    data class Move(val from: Int, val to: Int) : NativePlaybackQueueEdit
    data class Replace(val start: Int, val previousEnd: Int, val nextEnd: Int) : NativePlaybackQueueEdit
}

internal fun planNativePlaybackQueueEdit(
    previous: List<NativeMediaItemDescriptor>,
    next: List<NativeMediaItemDescriptor>
): NativePlaybackQueueEdit? {
    if (previous === next) return null
    val commonLength = minOf(previous.size, next.size)
    var start = 0
    while (start < commonLength && previous[start] == next[start]) start++
    if (start == previous.size && start == next.size) return null
    var previousEnd = previous.size
    var nextEnd = next.size
    while (previousEnd > start && nextEnd > start &&
        previous[previousEnd - 1] == next[nextEnd - 1]
    ) {
        previousEnd--
        nextEnd--
    }
    // A drag within this side can retain every Media3 item, including duplicates.
    if (previousEnd == nextEnd && previousEnd - start > 1) {
        val last = previousEnd - 1
        if (previous[start] == next[last] &&
            (start until last).all { previous[it + 1] == next[it] }
        ) {
            return NativePlaybackQueueEdit.Move(start, last)
        }
        if (previous[last] == next[start] &&
            (start until last).all { previous[it] == next[it + 1] }
        ) {
            return NativePlaybackQueueEdit.Move(last, start)
        }
    }
    return NativePlaybackQueueEdit.Replace(start, previousEnd, nextEnd)
}

/** Immutable queue structures are prepared once, independently of player state. */
internal class NativePlaybackQueue private constructor(
    val descriptors: List<NativeMediaItemDescriptor>,
    private val precomputedMediaItems: List<MediaItem>?,
    private val precomputedStoredItems: List<StoredNativePlaybackQueueItem>?,
    private val precomputedWakeMode: Int? = null
) {
    constructor(descriptors: List<NativeMediaItemDescriptor>) : this(descriptors, null, null, null)

    private val mediaItemsLazy = lazy {
        precomputedMediaItems ?: descriptors.map(::buildQueueMediaItem)
    }
    val mediaItems: List<MediaItem> by mediaItemsLazy

    private val storedItemsLazy = lazy {
        precomputedStoredItems ?: descriptors.map(::buildStoredQueueItem)
    }
    val storedItems: List<StoredNativePlaybackQueueItem> by storedItemsLazy

    private val wakeModeLazy = lazy {
        precomputedWakeMode ?: nativePlaybackWakeModeForUris(descriptors.asSequence().flatMap {
            sequenceOf(it.uri) + it.candidateUris.asSequence()
        }.asIterable())
    }
    val wakeMode: Int by wakeModeLazy

    val retainedUris: List<String> by lazy {
        descriptors.asSequence().flatMap { sequenceOf(it.path, it.uri, it.artUri) }
            .filterNotNull().filter { it.startsWith("content://", ignoreCase = true) }
            .map { it.substringBefore("::") }.distinct().toList()
    }

    fun dropFirst(): NativePlaybackQueue {
        if (descriptors.isEmpty()) return this
        val remainingDescriptors = descriptors.subList(1, descriptors.size).toList()
        val remainingMediaItems = if (mediaItemsLazy.isInitialized()) {
            mediaItems.subList(1, mediaItems.size).toList()
        } else {
            null
        }
        val remainingStoredItems = if (storedItemsLazy.isInitialized()) {
            storedItems.subList(1, storedItems.size).toList()
        } else {
            null
        }
        return NativePlaybackQueue(
            descriptors = remainingDescriptors,
            precomputedMediaItems = remainingMediaItems,
            precomputedStoredItems = remainingStoredItems
        )
    }

    fun withUpdatedArtwork(targetPath: String, artUri: String?): NativePlaybackQueue {
        val first = descriptors.indexOfFirst { it.path == targetPath && it.artUri != artUri }
        if (first < 0) return this
        // Keep lazy queues lazy and patch every occurrence of a repeated track.
        val updatedDescriptors = descriptors.toMutableList()
        val updatedMediaItems = if (mediaItemsLazy.isInitialized()) mediaItems.toMutableList() else null
        val updatedStoredItems = if (storedItemsLazy.isInitialized()) storedItems.toMutableList() else null
        for (index in first until descriptors.size) {
            val item = descriptors[index]
            if (item.path != targetPath || item.artUri == artUri) continue
            val updated = item.copy(artUri = artUri)
            updatedDescriptors[index] = updated
            if (updatedMediaItems != null) updatedMediaItems[index] = buildQueueMediaItem(updated)
            if (updatedStoredItems != null) {
                updatedStoredItems[index] = updatedStoredItems[index].copy(artUri = artUri)
            }
        }
        return NativePlaybackQueue(
            descriptors = updatedDescriptors,
            precomputedMediaItems = updatedMediaItems,
            precomputedStoredItems = updatedStoredItems,
            precomputedWakeMode = if (wakeModeLazy.isInitialized()) wakeMode else precomputedWakeMode
        )
    }

    fun prepare() {
        mediaItems
        storedItems
        wakeMode
        retainedUris
    }
}

private fun buildQueueMediaItem(descriptor: NativeMediaItemDescriptor): MediaItem {
    val metadata = MediaMetadata.Builder()
        .setTitle(descriptor.title)
    descriptor.artUri?.takeIf(String::isNotBlank)?.let {
        metadata.setArtworkUri(android.net.Uri.parse(it))
    }
    return MediaItem.Builder().setMediaId(descriptor.path).setUri(descriptor.uri)
        .setTag(descriptor)
        .setClippingConfiguration(
            MediaItem.ClippingConfiguration.Builder()
                .setStartPositionMs(descriptor.clipStartMs)
                .apply { descriptor.clipEndMs?.let(::setEndPositionMs) }.build()
        )
        .apply {
            if (android.net.Uri.parse(descriptor.uri).path?.endsWith(".m3u8", true) == true) {
                setMimeType(androidx.media3.common.MimeTypes.APPLICATION_M3U8)
            }
        }
        .setMediaMetadata(metadata.build()).build()
}

private fun buildStoredQueueItem(
    descriptor: NativeMediaItemDescriptor
): StoredNativePlaybackQueueItem = StoredNativePlaybackQueueItem(
    descriptor.path, descriptor.uri, descriptor.title, descriptor.subtitle,
    descriptor.artUri, descriptor.candidateUris, descriptor.usageDescriptor,
    descriptor.clipStartMs, descriptor.clipEndMs, descriptor.httpHeaders,
    descriptor.playOnceBeforeQueue
)

internal interface NativePlaybackQueuePreparationEnvironment {
    fun execute(task: () -> Unit)
    fun postMain(task: () -> Unit)
    fun shutdown()
}

internal class AndroidNativePlaybackQueuePreparationEnvironment(
    private val mainHandler: Handler
) : NativePlaybackQueuePreparationEnvironment {
    private val executor = Executors.newFixedThreadPool(2) { runnable ->
        Thread(runnable, "NativePlaybackQueue").apply { isDaemon = true }
    }
    override fun execute(task: () -> Unit) = executor.execute(task)
    override fun postMain(task: () -> Unit) { mainHandler.post(task) }
    override fun shutdown() { executor.shutdownNow() }
}

internal class NativePlaybackQueuePreparation(
    private val environment: NativePlaybackQueuePreparationEnvironment
) {
    internal enum class RequestKind { PLAYBACK_PREPARATION, QUEUE_EDIT }
    private val requests = mutableMapOf<String, PendingQueue>()
    private var closed = false

    fun prepareSession(
        args: NativePrepareSessionArguments,
        sessions: NativePlaybackSessionManager,
        isServiceCurrent: () -> Boolean,
        complete: (Result<NativePrepareSessionArguments>) -> Unit
    ) {
        val expectedSession = sessions.get(args.sessionId)
        prepare(
            args.sessionId,
            args.playbackQueue(),
            {
                sessions.get(args.sessionId) === expectedSession && isServiceCurrent()
            },
            kind = if (args.autoPlay || !args.deferPlayerCreation) {
                RequestKind.PLAYBACK_PREPARATION
            } else {
                RequestKind.QUEUE_EDIT
            }
        ) { prepared ->
            complete(prepared.map { queue ->
                args.copy(queue = queue.descriptors, candidateUris = emptyList(), preparedQueue = queue)
            })
        }
    }

    fun prepareRepeatOne(
        args: NativeRepeatOneArguments,
        sessions: NativePlaybackSessionManager,
        isServiceCurrent: () -> Boolean,
        complete: (Result<NativeRepeatOneArguments>) -> Unit
    ) {
        val session = sessions.get(args.sessionId)
        if (session == null || args.queue.isEmpty()) {
            complete(Result.success(args))
            return
        }
        prepare(args.sessionId, args.queue, {
            sessions.get(args.sessionId) === session && isServiceCurrent()
        }) { prepared -> complete(prepared.map { args.copy(preparedQueue = it) }) }
    }

    fun prepareUpdate(
        args: NativeUpdateQueueArguments,
        sessions: NativePlaybackSessionManager,
        isServiceCurrent: () -> Boolean,
        complete: (Result<NativePlaybackQueue?>) -> Unit
    ) {
        val session = sessions.get(args.sessionId)
        if (session == null || args.queueRevision < session.queueRevision || args.queue.isEmpty()) {
            complete(Result.success(null))
            return
        }
        session.queueRevision = args.queueRevision
        prepare(
            sessionId = args.sessionId,
            queue = args.queue,
            isCurrent = {
                sessions.get(args.sessionId) === session && isServiceCurrent() &&
                    session.queueRevision == args.queueRevision
            },
            complete = complete
        )
    }

    fun prepare(
        sessionId: String,
        queue: List<NativeMediaItemDescriptor>,
        isCurrent: () -> Boolean,
        kind: RequestKind = RequestKind.QUEUE_EDIT,
        complete: (Result<NativePlaybackQueue>) -> Unit
    ) {
        cancel(sessionId)
        val request = PendingQueue(kind, complete)
        if (closed) { request.cancel(); return }
        requests[sessionId] = request
        environment.execute {
            if (request.completed) return@execute
            val prepared = runCatching { NativePlaybackQueue(queue).also(NativePlaybackQueue::prepare) }
            environment.postMain {
                if (requests[sessionId] !== request) return@postMain
                requests.remove(sessionId)
                if (!closed && isCurrent()) request.finish(prepared) else request.cancel()
            }
        }
    }

    fun cancel(sessionId: String) {
        requests.remove(sessionId)?.cancel()
    }

    fun cancelPlaybackPreparations(): List<String> {
        val cancelledIds = mutableListOf<String>()
        for ((sessionId, request) in requests.toList()) {
            if (request.kind != RequestKind.PLAYBACK_PREPARATION || requests[sessionId] !== request) continue
            requests.remove(sessionId)
            cancelledIds += sessionId
            request.cancel(PlaybackPreparationCancelledException)
        }
        return cancelledIds
    }

    fun cancelAll() { requests.keys.toList().forEach(::cancel) }
    fun shutdown() { closed = true; cancelAll(); environment.shutdown() }

    private class PendingQueue(
        val kind: RequestKind,
        private val complete: (Result<NativePlaybackQueue>) -> Unit
    ) {
        @Volatile var completed = false
            private set
        fun finish(result: Result<NativePlaybackQueue>) {
            if (completed) return
            completed = true
            complete(result)
        }
        fun cancel(error: Throwable = IllegalStateException("Playback queue preparation was superseded.")) =
            finish(Result.failure(error))
    }
}

internal object PlaybackPreparationCancelledException : IllegalStateException(
    "Playback was cancelled because the audio device disconnected."
)
