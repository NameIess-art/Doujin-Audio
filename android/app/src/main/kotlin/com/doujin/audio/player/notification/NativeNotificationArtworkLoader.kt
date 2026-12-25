@file:androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])

package com.doujin.audio.player.notification

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.LruCache
import androidx.annotation.RequiresApi
import androidx.media3.common.util.BitmapLoader
import androidx.media3.common.util.Util
import com.doujin.audio.common.network.NetworkRouteRuntime
import com.doujin.audio.player.common.nativePlaybackRequestHeadersForHost
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.SettableFuture
import okhttp3.Call
import okhttp3.Request
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.Executor
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.roundToInt

internal class NativeNotificationArtworkLoader(
    private val context: Context,
    private val onArtworkLoaded: (String) -> Unit = {},
    private val postMain: (Runnable) -> Unit = defaultPostMain(),
    private val executor: Executor? = null,
    private val elapsedRealtimeMs: () -> Long = SystemClock::elapsedRealtime,
    private val loadFromUriOverride: ((Uri) -> Bitmap?)? = null,
    private val decodeBytesOverride: ((ByteArray) -> Bitmap?)? = null,
    private val callFactoryOverride: Call.Factory? = null
) : BitmapLoader {
    private val ownedExecutor: ExecutorService? = if (executor == null) {
        // Keep a slow remote artwork request from serializing the current track's
        // local artwork request. The cache and in-flight map still deduplicate
        // identical URIs, while the small fixed pool bounds background work.
        Executors.newFixedThreadPool(2) { runnable ->
            Thread(runnable, "doujin-notif-artwork").apply { isDaemon = true }
        }
    } else null
    private val workerExecutor: Executor
        get() = executor ?: checkNotNull(ownedExecutor)

    private val lock = Any()
    private val cache = LruCache<String, Bitmap>(MAX_CACHED_BITMAPS)
    private class ArtworkRequest(var shared: Boolean) {
        val future = SettableFuture.create<Bitmap>()
        var call: Call? = null
    }

    private val inFlight = mutableMapOf<String, ArtworkRequest>()
    private var notificationKey: String? = null
    private val failedUntilElapsedMs = LinkedHashMap<String, Long>()
    private val remoteHeadersByUri = LinkedHashMap<String, Map<String, String>>()
    @Volatile
    private var closed = false

    fun registerRemoteHeaders(artUri: String?, headers: Map<String, String>) {
        val key = artUri?.trim()?.takeIf(String::isNotEmpty) ?: return
        if (headers.isEmpty()) return
        val copy = LinkedHashMap(headers)
        synchronized(lock) {
            if (closed) return
            val previous = remoteHeadersByUri[key]
            remoteHeadersByUri.remove(key)
            remoteHeadersByUri[key] = copy
            while (remoteHeadersByUri.size > MAX_REMOTE_HEADER_ENTRIES) {
                val eldest = remoteHeadersByUri.keys.firstOrNull() ?: break
                remoteHeadersByUri.remove(eldest)
            }
            if (previous != copy) {
                failedUntilElapsedMs.remove(key)
            }
        }
    }

    private fun remoteHeadersFor(key: String): Map<String, String> =
        synchronized(lock) { remoteHeadersByUri[key].orEmpty() }

    fun peekCached(artUri: String?): Bitmap? {
        val key = artUri?.trim()?.takeIf(String::isNotEmpty) ?: return null
        return synchronized(lock) {
            cache.get(key)?.takeUnless(Bitmap::isRecycled)
        }
    }

    fun requestIfNeeded(artUri: String?) {
        val key = artUri?.trim()?.takeIf(String::isNotEmpty)
        val obsolete = synchronized(lock) {
            if (closed) return
            val previous = notificationKey
            notificationKey = key
            // Media3 may have joined the same request and still needs its future.
            if (previous != null && previous != key && inFlight[previous]?.shared == false) {
                inFlight.remove(previous)
            } else null
        }
        obsolete?.call?.cancel()
        obsolete?.future?.cancel(false)
        if (key != null) loadBitmap(Uri.parse(key), shared = false)
    }

    fun invalidate(artUri: String?) {
        val key = artUri?.trim()?.takeIf(String::isNotEmpty) ?: return
        synchronized(lock) {
            cache.remove(key)
            failedUntilElapsedMs.remove(key)
        }
    }

    fun shutdown() {
        val pending: List<ArtworkRequest>
        synchronized(lock) {
            if (closed) return
            closed = true
            pending = inFlight.values.toList()
            inFlight.clear()
            failedUntilElapsedMs.clear()
            remoteHeadersByUri.clear()
            cache.evictAll()
        }
        pending.forEach {
            it.call?.cancel()
            it.future.cancel(false)
        }
        ownedExecutor?.shutdownNow()
    }

    override fun supportsMimeType(mimeType: String): Boolean =
        Util.isBitmapFactorySupportedMimeType(mimeType)

    override fun decodeBitmap(data: ByteArray): ListenableFuture<Bitmap> {
        if (closed) {
            return Futures.immediateFailedFuture(IOException("Artwork loader is closed."))
        }
        val future = SettableFuture.create<Bitmap>()
        try {
            workerExecutor.execute {
                if (closed) {
                    future.setException(IOException("Artwork loader is closed."))
                    return@execute
                }
                val bitmap = runCatching {
                    decodeBytesOverride?.invoke(data) ?: decodeSampledBitmap(data, MAX_ARTWORK_DIMENSION_PX)
                }.getOrNull()
                if (bitmap != null) {
                    future.set(bitmap)
                } else {
                    future.setException(IOException("Failed to decode notification artwork bytes."))
                }
            }
        } catch (error: RuntimeException) {
            future.setException(IOException("Artwork decode rejected.", error))
        }
        return future
    }

    override fun loadBitmap(uri: Uri): ListenableFuture<Bitmap> = loadBitmap(uri, shared = true)

    private fun loadBitmap(uri: Uri, shared: Boolean): ListenableFuture<Bitmap> {
        val key = uri.toString().trim()
        if (key.isEmpty()) {
            return Futures.immediateFailedFuture(IOException("Artwork URI is empty."))
        }
        val request: ArtworkRequest
        synchronized(lock) {
            if (closed) {
                return Futures.immediateFailedFuture(IOException("Artwork loader is closed."))
            }
            cache.get(key)?.takeUnless(Bitmap::isRecycled)?.let { cached ->
                return Futures.immediateFuture(cached)
            }
            inFlight[key]?.let { existing ->
                if (shared) existing.shared = true
                return existing.future
            }
            if (!shared && (notificationKey != key ||
                    (failedUntilElapsedMs[key] ?: 0L) > elapsedRealtimeMs())) {
                return Futures.immediateCancelledFuture()
            }
            request = ArtworkRequest(shared)
            inFlight[key] = request
        }
        val future = request.future
        try {
            workerExecutor.execute {
                if (synchronized(lock) { inFlight[key] !== request }) return@execute
                val bitmap = runCatching {
                    loadBitmapBlocking(uri, request)
                }.getOrNull()?.takeUnless(Bitmap::isRecycled)

                val shouldNotify: Boolean
                synchronized(lock) {
                    if (inFlight[key] !== request) return@execute
                    inFlight.remove(key)
                    if (bitmap != null && !closed) {
                        cache.put(key, bitmap)
                        failedUntilElapsedMs.remove(key)
                        shouldNotify = true
                    } else {
                        if (!closed) {
                            recordFailureLocked(key, elapsedRealtimeMs() + FAILURE_COOLDOWN_MS)
                        }
                        shouldNotify = false
                    }
                }
                if (bitmap != null && !closed) {
                    future.set(bitmap)
                    if (shouldNotify) {
                        postMain(Runnable {
                            if (!closed) onArtworkLoaded(key)
                        })
                    }
                } else {
                    future.setException(IOException("Unable to load notification artwork: $key"))
                }
            }
        } catch (error: RuntimeException) {
            synchronized(lock) {
                if (inFlight[key] === request) {
                    inFlight.remove(key)
                }
            }
            future.setException(IOException("Artwork request rejected.", error))
        }
        return future
    }

    private fun recordFailureLocked(key: String, retryAfterMs: Long) {
        failedUntilElapsedMs.remove(key)
        failedUntilElapsedMs[key] = retryAfterMs
        while (failedUntilElapsedMs.size > MAX_FAILED_URI_ENTRIES) {
            val eldest = failedUntilElapsedMs.keys.firstOrNull() ?: break
            failedUntilElapsedMs.remove(eldest)
        }
    }

    private fun loadBitmapBlocking(uri: Uri, request: ArtworkRequest): Bitmap? {
        loadFromUriOverride?.let { return it(uri) }
        return when (uri.scheme?.lowercase()) {
            "file" -> loadFileBitmap(uri)
            "content" -> loadContentBitmap(uri)
            "http", "https" -> loadRemoteBitmap(uri, request)
            null, "" -> loadFilePathBitmap(uri.toString())
            else -> null
        }
    }

    private fun loadFileBitmap(uri: Uri): Bitmap? =
        uri.path?.let(::loadFilePathBitmap)

    private fun loadFilePathBitmap(path: String): Bitmap? {
        val file = File(path)
        if (!file.isFile || !file.canRead()) return null
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, bounds)
        if (bounds.outWidth > 0 && bounds.outHeight > 0) {
            val decodeOptions = BitmapFactory.Options().apply {
                inSampleSize = computeNotificationArtworkSampleSize(
                    bounds.outWidth,
                    bounds.outHeight,
                    MAX_ARTWORK_DIMENSION_PX
                )
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            BitmapFactory.decodeFile(file.absolutePath, decodeOptions)?.let { decoded ->
                return scaleDownBitmapIfNeeded(decoded, MAX_ARTWORK_DIMENSION_PX)
            }
        }
        return decodeFileWithImageDecoder(file, MAX_ARTWORK_DIMENSION_PX)
    }

    private fun loadContentBitmap(uri: Uri): Bitmap? {
        val resolver = context.contentResolver
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        val opened = resolver.openInputStream(uri)?.use { stream ->
            BitmapFactory.decodeStream(stream, null, bounds)
            true
        } ?: return null
        if (opened && bounds.outWidth > 0 && bounds.outHeight > 0) {
            val decodeOptions = BitmapFactory.Options().apply {
                inSampleSize = computeNotificationArtworkSampleSize(
                    bounds.outWidth,
                    bounds.outHeight,
                    MAX_ARTWORK_DIMENSION_PX
                )
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            resolver.openInputStream(uri)?.use { stream ->
                BitmapFactory.decodeStream(stream, null, decodeOptions)
            }?.let { decoded ->
                return scaleDownBitmapIfNeeded(decoded, MAX_ARTWORK_DIMENSION_PX)
            }
        }
        return decodeContentWithImageDecoder(uri, MAX_ARTWORK_DIMENSION_PX)
    }

    private fun loadRemoteBitmap(uri: Uri, request: ArtworkRequest): Bitmap? {
        val key = uri.toString().trim()
        // Reuse Flutter's persistent CoverArtworkStore remote cache before
        // issuing a duplicate OkHttp request for the same artwork URL.
        findCachedRemoteCoverFile(uri)?.let { cachedFile ->
            loadFilePathBitmap(cachedFile.absolutePath)?.let { return it }
        }
        val requestUrl = stripUriFragment(uri)
        val requestBuilder = Request.Builder().url(requestUrl)
        val mergedHeaders = LinkedHashMap<String, String>()
        mergedHeaders.putAll(nativePlaybackRequestHeadersForHost(uri.host))
        mergedHeaders.putAll(remoteHeadersFor(key))
        mergedHeaders.forEach { (name, value) ->
            requestBuilder.header(name, value)
        }
        val client = callFactoryOverride ?: NetworkRouteRuntime.get(context)
        val call = client.newCall(requestBuilder.build())
        synchronized(lock) {
            if (inFlight[key] !== request) return null
            request.call = call
        }
        call.execute().use { response ->
            if (!response.isSuccessful) return null
            val body = response.body ?: return null
            val contentLength = body.contentLength()
            if (contentLength > MAX_REMOTE_ARTWORK_BYTES) return null
            val bytes = readBoundedBytes(body.byteStream(), MAX_REMOTE_ARTWORK_BYTES) ?: return null
            return decodeSampledBitmap(bytes, MAX_ARTWORK_DIMENSION_PX)
        }
    }

    private fun decodeFileWithImageDecoder(file: File, maxDimensionPx: Int): Bitmap? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return null
        return runCatching {
            decodeWithImageDecoder(ImageDecoder.createSource(file), maxDimensionPx)
        }.getOrNull()
    }

    private fun decodeContentWithImageDecoder(uri: Uri, maxDimensionPx: Int): Bitmap? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return null
        return runCatching {
            decodeWithImageDecoder(
                ImageDecoder.createSource(context.contentResolver, uri),
                maxDimensionPx
            )
        }.getOrNull()
    }

    private fun findCachedRemoteCoverFile(uri: Uri): File? {
        val filesDir = context.filesDir ?: return null
        val normalizedUrl = normalizeRemoteArtworkUrl(uri)
        val stem = sha1Hex(normalizedUrl)
        val candidate = File(File(File(filesDir, COVER_ARTWORK_STORE_DIR), "remote"), "$stem.image")
        return candidate.takeIf { it.isFile && it.canRead() && it.length() > 0L }
    }

    internal companion object {
        private const val COVER_ARTWORK_STORE_DIR = "cover_artwork_v1"
        const val MAX_ARTWORK_DIMENSION_PX = 512
        const val MAX_CACHED_BITMAPS = 8
        const val MAX_FAILED_URI_ENTRIES = 24
        const val MAX_REMOTE_HEADER_ENTRIES = 24
        const val FAILURE_COOLDOWN_MS = 30_000L
        const val MAX_REMOTE_ARTWORK_BYTES = 10 * 1024 * 1024

        private fun defaultPostMain(): (Runnable) -> Unit {
            val handler = Handler(Looper.getMainLooper())
            return { runnable -> handler.post(runnable) }
        }
    }
}

internal fun computeNotificationArtworkSampleSize(
    width: Int,
    height: Int,
    maxDimensionPx: Int
): Int {
    if (width <= 0 || height <= 0 || maxDimensionPx <= 0) return 1
    var sampleSize = 1
    var sampledWidth = width
    var sampledHeight = height
    while (max(sampledWidth, sampledHeight) > maxDimensionPx * 2) {
        sampleSize *= 2
        sampledWidth /= 2
        sampledHeight /= 2
    }
    return sampleSize
}

internal fun decodeSampledBitmap(bytes: ByteArray, maxDimensionPx: Int): Bitmap? {
    if (bytes.isEmpty()) return null
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
    if (bounds.outWidth > 0 && bounds.outHeight > 0) {
        val options = BitmapFactory.Options().apply {
            inSampleSize = computeNotificationArtworkSampleSize(
                bounds.outWidth,
                bounds.outHeight,
                maxDimensionPx
            )
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)?.let { decoded ->
            return scaleDownBitmapIfNeeded(decoded, maxDimensionPx)
        }
    }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
        return runCatching {
            decodeWithImageDecoder(ImageDecoder.createSource(ByteBuffer.wrap(bytes)), maxDimensionPx)
        }.getOrNull()
    }
    return null
}

@RequiresApi(Build.VERSION_CODES.P)
private fun decodeWithImageDecoder(source: ImageDecoder.Source, maxDimensionPx: Int): Bitmap =
    ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
        // Software bitmaps are required for Notification largeIcon, MediaMetadata, and RemoteViews IPC.
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        val width = info.size.width
        val height = info.size.height
        val maxSide = max(width, height)
        if (maxSide > maxDimensionPx && maxDimensionPx > 0) {
            val scale = maxDimensionPx.toFloat() / maxSide.toFloat()
            decoder.setTargetSize(
                (width * scale).roundToInt().coerceAtLeast(1),
                (height * scale).roundToInt().coerceAtLeast(1)
            )
        }
    }

internal fun stripUriFragment(uri: Uri): String =
    if (uri.fragment.isNullOrEmpty()) uri.toString().trim()
    else uri.buildUpon().fragment(null).build().toString().trim()

internal fun artworkOriginKey(rawUri: String?): String? {
    val trimmed = rawUri?.trim()?.takeIf(String::isNotEmpty) ?: return null
    val parsed = Uri.parse(trimmed)
    val scheme = parsed.scheme?.lowercase(Locale.US)?.takeIf { it == "http" || it == "https" } ?: return null
    val host = parsed.host?.lowercase(Locale.US)?.takeIf(String::isNotEmpty) ?: return null
    val port = when {
        parsed.port >= 0 -> parsed.port
        scheme == "https" -> 443
        else -> 80
    }
    return "$scheme://$host:$port"
}

internal fun scaleDownBitmapIfNeeded(bitmap: Bitmap, maxDimensionPx: Int): Bitmap {
    val maxSide = max(bitmap.width, bitmap.height)
    if (maxSide <= maxDimensionPx || maxDimensionPx <= 0) return bitmap
    val scale = maxDimensionPx.toFloat() / maxSide.toFloat()
    val targetWidth = (bitmap.width * scale).roundToInt().coerceAtLeast(1)
    val targetHeight = (bitmap.height * scale).roundToInt().coerceAtLeast(1)
    val scaled = Bitmap.createScaledBitmap(bitmap, targetWidth, targetHeight, true)
    if (scaled !== bitmap) {
        bitmap.recycle()
    }
    return scaled
}

internal fun readBoundedBytes(stream: InputStream, maxBytes: Int): ByteArray? {
    val output = ByteArrayOutputStream()
    val buffer = ByteArray(8192)
    var total = 0
    while (true) {
        val read = stream.read(buffer)
        if (read < 0) break
        total += read
        if (total > maxBytes) return null
        output.write(buffer, 0, read)
    }
    return output.toByteArray()
}

internal fun normalizeRemoteArtworkUrl(uri: Uri): String {
    val raw = uri.toString().trim()
    val scheme = uri.scheme?.lowercase(Locale.US)
    val host = uri.host?.lowercase(Locale.US)
    if (scheme.isNullOrEmpty() || host.isNullOrEmpty()) return raw
    if (uri.scheme == scheme && uri.host == host) return raw
    return uri.buildUpon().scheme(scheme).authority(
        if (uri.port >= 0) "$host:${uri.port}" else host
    ).build().toString()
}

internal fun sha1Hex(value: String): String {
    val digest = MessageDigest.getInstance("SHA-1").digest(value.toByteArray(Charsets.UTF_8))
    return digest.joinToString("") { byte -> "%02x".format(Locale.US, byte) }
}
