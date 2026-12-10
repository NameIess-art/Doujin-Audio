package com.doujin.audio.metadata

import android.content.Context
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.locks.ReentrantLock
import kotlin.math.roundToInt

internal const val VIDEO_FRAME_MAX_EDGE_PX = 1200

internal fun videoFrameCacheKey(trackPath: String, modifiedAtMs: Long?): String =
    "$trackPath|${modifiedAtMs ?: 0L}|v3"

internal data class VideoFrameSize(
    val width: Int,
    val height: Int
)

internal fun calculateVideoFrameSize(
    width: Int,
    height: Int,
    maxEdge: Int = VIDEO_FRAME_MAX_EDGE_PX
): VideoFrameSize? {
    if (width <= 0 || height <= 0 || maxEdge <= 0) return null
    val sourceMaxEdge = maxOf(width, height)
    if (sourceMaxEdge <= maxEdge) {
        return VideoFrameSize(width = width, height = height)
    }
    val scale = maxEdge.toDouble() / sourceMaxEdge
    return VideoFrameSize(
        width = (width * scale).roundToInt().coerceAtLeast(1),
        height = (height * scale).roundToInt().coerceAtLeast(1)
    )
}

internal fun shouldDecodeLegacyVideoFrame(
    width: Int?,
    height: Int?,
    maxEdge: Int = VIDEO_FRAME_MAX_EDGE_PX
): Boolean =
    width != null &&
        height != null &&
        width > 0 &&
        height > 0 &&
        maxOf(width, height) <= maxEdge

internal class FileCacheVideoFrameResolver(
    private val context: Context,
    private val cacheDir: File,
    private val touchCacheFile: (File) -> Unit,
    private val resolveFilePath: (String) -> String?
) {
    fun resolve(trackPath: String, modifiedAtMs: Long?): String? {
        val coverCacheDir = File(cacheDir, "doujin_audio_covers")
        if (!coverCacheDir.exists()) {
            coverCacheDir.mkdirs()
        }
        val cacheKey = videoFrameCacheKey(trackPath, modifiedAtMs)
        val outputFile = File(
            coverCacheDir,
            artworkCacheFileName(cacheKey.toByteArray(Charsets.UTF_8), "video_frame", "jpg")
        )
        if (outputFile.exists() && outputFile.length() > 0L) {
            touchCacheFile(outputFile)
            return outputFile.absolutePath
        }

        return withKeyLock(outputFile.absolutePath) {
            if (outputFile.exists() && outputFile.length() > 0L) {
                touchCacheFile(outputFile)
                return@withKeyLock outputFile.absolutePath
            }
            extractAndCache(trackPath, coverCacheDir, outputFile)
        }
    }

    private fun extractAndCache(
        trackPath: String,
        coverCacheDir: File,
        outputFile: File
    ): String? {
        var retriever: MediaMetadataRetriever? = null
        var tempFile: File? = null
        try {
            retriever = MediaMetadataRetriever()
            if (trackPath.startsWith("content://")) {
                val filePath = resolveFilePath(trackPath)?.takeIf { path ->
                    val file = File(path)
                    file.isFile && file.canRead()
                }
                if (filePath != null) {
                    try {
                        retriever.setDataSource(filePath)
                    } catch (_: Exception) {
                        retriever.setDataSource(context, Uri.parse(trackPath))
                    }
                } else {
                    retriever.setDataSource(context, Uri.parse(trackPath))
                }
            } else {
                retriever.setDataSource(trackPath)
            }

            val durationMs = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull()
                ?: 0L
            val sourceWidth = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                ?.toIntOrNull()
            val sourceHeight = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                ?.toIntOrNull()
            val frameSize = if (sourceWidth != null && sourceHeight != null) {
                calculateVideoFrameSize(sourceWidth, sourceHeight)
            } else {
                null
            }
            if (frameSize == null) return null
            if (
                Build.VERSION.SDK_INT < Build.VERSION_CODES.O_MR1 &&
                !shouldDecodeLegacyVideoFrame(sourceWidth, sourceHeight)
            ) {
                return null
            }

            val bitmap = selectFrame(durationMs) { timestampUs, option ->
                frameAtTime(retriever, timestampUs, option, frameSize)
            } ?: return null
            try {
                tempFile = File.createTempFile("video_frame_", ".tmp", coverCacheDir)
                FileOutputStream(tempFile).use { output ->
                    check(bitmap.compress(Bitmap.CompressFormat.JPEG, 88, output)) {
                        "Video frame compression failed."
                    }
                    output.flush()
                }
                check(tempFile.length() > 0L) { "Video frame cache is empty." }
                if (!tempFile.renameTo(outputFile)) {
                    if (outputFile.exists() && outputFile.length() > 0L) {
                        tempFile.delete()
                    } else {
                        outputFile.delete()
                        check(tempFile.renameTo(outputFile)) {
                            "Video frame cache commit failed."
                        }
                    }
                }
                tempFile = null
                touchCacheFile(outputFile)
                return outputFile.absolutePath
            } finally {
                bitmap.recycle()
            }
        } catch (_: OutOfMemoryError) {
            tempFile?.delete()
            return null
        } catch (_: Exception) {
            tempFile?.delete()
            return null
        } finally {
            tempFile?.delete()
            try {
                retriever?.release()
            } catch (_: Exception) {
                // Releasing a failed native retriever is best effort.
            }
        }
    }

    internal fun selectFrame(
        durationMs: Long,
        decodeFrame: (timestampUs: Long, option: Int) -> Bitmap?
    ): Bitmap? {
        var fallbackFrame: Bitmap? = null
        fun tryCandidate(timestampUs: Long, option: Int): Bitmap? {
            val frame = decodeFrame(timestampUs, option) ?: return null
            if (!isBlankBitmap(frame)) {
                fallbackFrame?.recycle()
                fallbackFrame = null
                return frame
            }
            if (fallbackFrame == null) {
                fallbackFrame = frame
            } else {
                frame.recycle()
            }
            return null
        }

        try {
            if (durationMs > 3000L) {
                val timestampsUs = longArrayOf(
                    durationMs * 300L,
                    durationMs * 500L,
                    durationMs * 700L,
                    durationMs * 150L
                )
                // Use keyframe seeks first to avoid decoding full GOPs on long videos.
                for (timestampUs in timestampsUs) {
                    tryCandidate(timestampUs, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)?.let { return it }
                }
            }

            val fallbackTimestampsUs = longArrayOf(1_000_000L, 0L)
            for (timestampUs in fallbackTimestampsUs) {
                tryCandidate(timestampUs, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)?.let { return it }
            }
            for (timestampUs in fallbackTimestampsUs) {
                tryCandidate(timestampUs, MediaMetadataRetriever.OPTION_CLOSEST)?.let { return it }
            }
            return fallbackFrame
        } catch (error: Throwable) {
            fallbackFrame?.recycle()
            throw error
        }
    }

    private fun frameAtTime(
        retriever: MediaMetadataRetriever,
        timestampUs: Long,
        option: Int,
        frameSize: VideoFrameSize
    ): Bitmap? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            retriever.getScaledFrameAtTime(
                timestampUs,
                option,
                frameSize.width,
                frameSize.height
            )
        } else {
            retriever.getFrameAtTime(timestampUs, option)
        }
    }

    internal fun isBlankBitmap(bitmap: Bitmap): Boolean {
        val width = bitmap.width
        val height = bitmap.height
        if (width == 0 || height == 0) return true

        val stepX = (width / 10).coerceAtLeast(1)
        val stepY = (height / 10).coerceAtLeast(1)
        val rowPixels = IntArray(width)
        var darkPixels = 0
        var lightPixels = 0
        var totalSamples = 0

        for (y in 0 until height step stepY) {
            bitmap.getPixels(rowPixels, 0, width, 0, y, width, 1)
            for (x in 0 until width step stepX) {
                val pixel = rowPixels[x]
                val red = (pixel shr 16) and 0xFF
                val green = (pixel shr 8) and 0xFF
                val blue = pixel and 0xFF
                val luminance = (77 * red + 150 * green + 29 * blue) shr 8
                if (luminance < 20) darkPixels++
                if (luminance > 235) lightPixels++
                totalSamples++
            }
        }

        return totalSamples == 0 ||
            darkPixels > totalSamples * 0.95 ||
            lightPixels > totalSamples * 0.95
    }

    private companion object {
        private class LockEntry(
            val lock: ReentrantLock = ReentrantLock(),
            var references: Int = 0
        )

        private val lockMonitor = Any()
        private val keyLocks = mutableMapOf<String, LockEntry>()

        private fun <T> withKeyLock(key: String, action: () -> T): T {
            val entry = synchronized(lockMonitor) {
                keyLocks.getOrPut(key) { LockEntry() }.also { it.references++ }
            }
            entry.lock.lock()
            try {
                return action()
            } finally {
                entry.lock.unlock()
                synchronized(lockMonitor) {
                    entry.references--
                    if (entry.references == 0 && keyLocks[key] === entry) {
                        keyLocks.remove(key)
                    }
                }
            }
        }
    }
}
