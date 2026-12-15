package com.doujin.audio.storage

import android.content.ContentResolver
import java.io.InputStream

internal class LanDocumentStreams(private val documents: DocumentStorageOperations) {
    private val streams = mutableMapOf<Long, InputStream>()
    private var nextId = 0L
    private var closed = false

    fun open(path: String): Map<String, Long> {
        val uri = requireNotNull(documents.resolveDocumentUri(path))
        require(uri.scheme == ContentResolver.SCHEME_CONTENT)
        val descriptor = checkNotNull(documents.contentResolverForPermissions.openAssetFileDescriptor(uri, "r"))
        try {
            val length = descriptor.length
            check(length >= 0) { "Document length unavailable" }
            synchronized(this) {
                check(!closed && streams.size < 32)
                val id = ++nextId
                streams[id] = descriptor.createInputStream()
                return mapOf("id" to id, "length" to length)
            }
        } catch (error: Exception) {
            descriptor.close()
            throw error
        }
    }

    fun read(id: Long, skip: Long, count: Int): ByteArray {
        require(skip >= 0 && count in 1..262144)
        val stream = synchronized(this) { checkNotNull(streams[id]) }
        var remaining = skip
        var discardBuffer: ByteArray? = null
        while (remaining > 0) {
            val skipped = stream.skip(remaining)
            if (skipped > 0) {
                remaining -= skipped
            } else {
                val buffer = discardBuffer ?: ByteArray(minOf(remaining, 16384L).toInt()).also {
                    discardBuffer = it
                }
                val toRead = minOf(remaining, buffer.size.toLong()).toInt()
                val drained = stream.read(buffer, 0, toRead)
                check(drained > 0) { "Unexpected end of document" }
                remaining -= drained.toLong()
            }
        }
        val bytes = ByteArray(count)
        val read = stream.read(bytes)
        check(read > 0) { "Unexpected end of document" }
        return if (read == count) bytes else bytes.copyOf(read)
    }

    fun close(id: Long) {
        synchronized(this) { streams.remove(id) }?.close()
    }

    fun shutdown() {
        val pending = synchronized(this) {
            closed = true
            streams.values.toList().also { streams.clear() }
        }
        pending.forEach { runCatching { it.close() } }
    }
}
