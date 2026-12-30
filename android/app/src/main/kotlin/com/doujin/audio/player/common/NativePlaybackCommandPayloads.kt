package com.doujin.audio.player.common

import com.doujin.audio.player.session.*
import java.net.URI

internal const val NATIVE_PLAYBACK_SPEED_MIN = 0.25
internal const val NATIVE_PLAYBACK_SPEED_MAX = 3.0
internal val NATIVE_PLAYBACK_SPEED_RANGE =
    NATIVE_PLAYBACK_SPEED_MIN..NATIVE_PLAYBACK_SPEED_MAX

internal data class NativePrepareSessionArguments(
    val sessionId: String,
    val uri: String,
    val path: String,
    val title: String,
    val subtitle: String?,
    val artUri: String?,
    val startPositionMs: Long,
    val autoPlay: Boolean,
    val volume: Float,
    val speed: Float,
    val audioEffects: NativeAudioEffects,
    val repeatOne: Boolean,
    val queue: List<NativeMediaItemDescriptor>,
    val queueStartIndex: Int,
    val repeatAll: Boolean,
    val shuffle: Boolean,
    val candidateUris: List<String>,
    val deferPlayerCreation: Boolean,
    val isTemporary: Boolean = false,
    val preparedQueue: NativePlaybackQueue? = null,
    val preparationGeneration: Long = 0L,
    val reuseExistingQueue: Boolean = false,
    val explicitPath: String? = null
) {
    fun storedDefinition(): StoredNativePlaybackSession {
        val items = playbackQueue()
        val current = items[queueStartIndex]
        return StoredNativePlaybackSession(
            sessionId, current.uri, current.path, current.title, current.subtitle, current.artUri,
            startPositionMs, volume, speed, audioEffects.skipSilenceEnabled,
            audioEffects.noiseReductionEnabled, audioEffects.eqEnabled, audioEffects.eqPresetId,
            audioEffects.eqBandLevels, audioEffects.volumeNormalizationEnabled, audioEffects.panning,
            repeatOne, repeatAll, shuffle, queueStartIndex,
            NativePlaybackQueue(items).storedItems, audioEffects.channelSwapEnabled,
            playing = false, playWhenReady = false, isTemporary = isTemporary,
            frontBack = audioEffects.frontBack,
            pitch = audioEffects.pitch,
            stereoWidth = audioEffects.stereoWidth,
            peakLimiterEnabled = audioEffects.peakLimiterEnabled,
            autoOrbitEnabled = audioEffects.autoOrbitEnabled,
            autoOrbitSpeed = audioEffects.autoOrbitSpeed
        )
    }

    fun playbackQueue(): List<NativeMediaItemDescriptor> {
        if (candidateUris.isEmpty()) return queue
        return queue.toMutableList().also {
            it[queueStartIndex] = it[queueStartIndex].withPlaybackCandidateUris(candidateUris)
        }
    }
}

internal data class NativeRepeatOneArguments(
    val sessionId: String,
    val repeatOne: Boolean,
    val queue: List<NativeMediaItemDescriptor>,
    val queueStartIndex: Int,
    val repeatAll: Boolean,
    val shuffle: Boolean,
    val preparedQueue: NativePlaybackQueue? = null
)

internal data class NativeUpdateQueueArguments(
    val sessionId: String,
    val queue: List<NativeMediaItemDescriptor>,
    val queueStartIndex: Int,
    val queueRevision: Long,
    val repeatOne: Boolean,
    val repeatAll: Boolean,
    val shuffle: Boolean
)

internal object NativePlaybackCommandPayloads {
    fun parseUpdateQueue(raw: Map<String, Any?>): NativeUpdateQueueArguments {
        val queue = parseQueue(raw.requiredList("queue"))
        val index = raw.optionalInt("queueStartIndex") ?: 0
        require(queue.isEmpty() && index == 0 || index in queue.indices) { "Invalid queueStartIndex." }
        return NativeUpdateQueueArguments(
            sessionId = raw.requiredString("sessionId"), queue = queue, queueStartIndex = index,
            queueRevision = raw.requiredLong("queueRevision", 0L),
            repeatOne = raw.requiredBoolean("repeatOne"),
            repeatAll = raw.requiredBoolean("repeatAll"),
            shuffle = raw.requiredBoolean("shuffle")
        )
    }

    fun parseRepeatOne(raw: Map<String, Any?>): NativeRepeatOneArguments {
        val queue = parseQueue(raw["queue"])
        val queueStartIndex = raw.optionalInt("queueStartIndex") ?: 0
        require(queue.isEmpty() && queueStartIndex == 0 || queueStartIndex in queue.indices) {
            "Invalid queueStartIndex."
        }
        return NativeRepeatOneArguments(
            sessionId = raw.requiredString("sessionId"),
            repeatOne = raw.requiredBoolean("repeatOne"),
            queue = queue,
            queueStartIndex = queueStartIndex,
            repeatAll = raw.requiredBoolean("repeatAll"),
            shuffle = raw.requiredBoolean("shuffle")
        )
    }

    fun parsePrepareSession(raw: Map<String, Any?>): NativePrepareSessionArguments {
        val sessionId = raw.requiredString("sessionId")
        val uri = raw.requiredUri("uri")
        val explicitPath = raw.optionalString("path")?.takeIf { it.isNotBlank() }
        val path = explicitPath ?: uri
        val title = raw.requiredString("title")
        val subtitle = raw.optionalString("subtitle")
        val artUri = raw.optionalString("artUri")?.also(::requireSupportedUri)
        val startPositionMs = raw.requiredLong("startPositionMs", minimum = 0L)
        val volume = raw.requiredFiniteDouble("volume", 0.0..3.0).toFloat()
        val speed = raw.requiredFiniteDouble("speed", NATIVE_PLAYBACK_SPEED_RANGE).toFloat()
        val audioEffects = parseAudioEffects(raw.requiredMap("audioEffects"))
        val reuseExistingQueue = raw.optionalBoolean("reuseExistingQueue") == true
        val queue = parseQueue(raw["queue"])
        val queueStartIndex = raw.optionalInt("queueStartIndex") ?: 0
        val candidateUris = parseCandidateUris(raw["candidateUris"])
        if (reuseExistingQueue) {
            require(queueStartIndex >= 0 && (queue.isEmpty() || queueStartIndex in queue.indices)) {
                "Invalid queueStartIndex."
            }
        } else {
            require(queue.isEmpty() && queueStartIndex == 0 || queueStartIndex in queue.indices) {
                "Invalid queueStartIndex."
            }
        }
        return NativePrepareSessionArguments(
            sessionId = sessionId,
            uri = uri,
            path = path,
            title = title,
            subtitle = subtitle,
            artUri = artUri,
            startPositionMs = startPositionMs,
            autoPlay = raw.requiredBoolean("autoPlay"),
            volume = volume,
            speed = speed,
            audioEffects = audioEffects,
            repeatOne = raw.requiredBoolean("repeatOne"),
            queue = if (reuseExistingQueue) {
                queue
            } else {
                queue.ifEmpty {
                    listOf(NativeMediaItemDescriptor(path, uri, title, subtitle, artUri))
                }
            },
            queueStartIndex = queueStartIndex,
            repeatAll = raw.requiredBoolean("repeatAll"),
            shuffle = raw.requiredBoolean("shuffle"),
            candidateUris = candidateUris,
            deferPlayerCreation = raw.requiredBoolean("deferPlayerCreation"),
            isTemporary = raw.optionalBoolean("isTemporary") ?: false,
            reuseExistingQueue = reuseExistingQueue,
            explicitPath = explicitPath
        )
    }

    internal fun parseCandidateUris(raw: Any?): List<String> {
        if (raw == null) return emptyList()
        val values = raw as? List<*>
            ?: throw IllegalArgumentException("candidateUris must be a list.")
        val candidates = LinkedHashSet<String>()
        values.forEach { value ->
            val candidate = (value as? String)?.trim()
                ?.takeIf(String::isNotEmpty)
                ?: throw IllegalArgumentException("candidateUris must contain non-empty strings.")
            val uri = try {
                URI(candidate)
            } catch (_: Exception) {
                throw IllegalArgumentException("Invalid candidate URI.")
            }
            require(uri.scheme?.lowercase() in setOf("http", "https") && !uri.host.isNullOrBlank()) {
                "Candidate URI must use HTTP or HTTPS."
            }
            candidates += candidate
        }
        return candidates.toList()
    }

    fun parseQueue(rawQueue: Any?): List<NativeMediaItemDescriptor> {
        if (rawQueue == null) return emptyList()
        require(rawQueue is List<*>) { "Invalid queue." }
        return rawQueue.mapIndexed { index, rawItem ->
            require(rawItem is Map<*, *>) { "Invalid queue item at index $index." }
            val uri = rawItem.requiredString("uri").also(::requireSupportedUri)
            NativeMediaItemDescriptor(
                path = rawItem.optionalString("path")?.takeIf { it.isNotBlank() } ?: uri,
                uri = uri,
                title = rawItem.requiredString("title"),
                subtitle = rawItem.optionalString("subtitle"),
                artUri = rawItem.optionalString("artUri")?.also(::requireSupportedUri),
                clipStartMs = if (rawItem.containsKey("clipStartMs")) rawItem.requiredLong("clipStartMs", 0L) else 0L,
                clipEndMs = if (rawItem["clipEndMs"] != null) rawItem.requiredLong("clipEndMs", 1L).also { end ->
                    require(end > ((rawItem["clipStartMs"] as? Number)?.toLong() ?: 0L)) { "Invalid chapter range." }
                } else null,
                httpHeaders = rawItem["httpHeaders"]?.let { headers ->
                    require(headers is Map<*, *>) { "Invalid HTTP headers." }
                    headers.entries.associate { (key, value) ->
                        require(key is String && value is String) { "Invalid HTTP header." }
                        key to value
                    }
                } ?: emptyMap(),
                usageDescriptor = (rawItem["usageDescriptor"] as? Map<*, *>)?.entries?.associate { (key, value) -> key.toString() to value },
                playOnceBeforeQueue = if (rawItem.containsKey("playOnceBeforeQueue")) {
                    rawItem.requiredBoolean("playOnceBeforeQueue").also {
                        require(!it || index == 0) { "The one-time item must lead the queue." }
                    }
                } else false
            ).withPlaybackCandidateUris(parseCandidateUris(rawItem["candidateUris"]))
        }
    }

    fun parseAudioEffects(rawEffects: Map<*, *>): NativeAudioEffects {
        val pitch = (rawEffects["pitch"] as? Number)?.toDouble()
            ?.takeIf { it.isFinite() }?.coerceIn(0.5, 2.0)?.toFloat() ?: 1f
        val stereoWidth = (rawEffects["stereoWidth"] as? Number)?.toDouble()
            ?.takeIf { it.isFinite() }?.coerceIn(0.0, 1.0)?.toFloat() ?: 1f
        val peakLimiterEnabled = rawEffects["peakLimiterEnabled"] as? Boolean ?: false
        val autoOrbitEnabled = rawEffects["autoOrbitEnabled"] as? Boolean ?: false
        val autoOrbitSpeed = (rawEffects["autoOrbitSpeed"] as? Number)?.toDouble()
            ?.takeIf { it.isFinite() }?.coerceIn(0.5, 2.0)?.toFloat() ?: 1f
        return NativeAudioEffects(
            skipSilenceEnabled = rawEffects.requiredBoolean("skipSilenceEnabled"),
            noiseReductionEnabled = rawEffects.requiredBoolean("noiseReductionEnabled"),
            eqEnabled = rawEffects.requiredBoolean("eqEnabled"),
            eqPresetId = rawEffects.requiredNullableString("eqPresetId")?.takeIf { it.isNotBlank() },
            eqBandLevels = parseEqBandLevels(rawEffects.requiredList("eqBandLevels")),
            channelSwapEnabled = rawEffects.requiredBoolean("channelSwapEnabled"),
            volumeNormalizationEnabled = rawEffects.requiredBoolean("volumeNormalizationEnabled"),
            panning = rawEffects.requiredFiniteDouble("panning", -1.0..1.0).toFloat(),
            frontBack = rawEffects.requiredFiniteDouble("frontBack", -1.0..1.0).toFloat(),
            pitch = pitch,
            stereoWidth = stereoWidth,
            peakLimiterEnabled = peakLimiterEnabled,
            autoOrbitEnabled = autoOrbitEnabled,
            autoOrbitSpeed = autoOrbitSpeed
        )
    }

    private fun parseEqBandLevels(levels: List<*>): Map<Int, Float> {
        return buildMap {
            levels.forEachIndexed { index, rawItem ->
                require(rawItem is Map<*, *>) { "Invalid EQ band at index $index." }
                val frequencyHz = rawItem.requiredInt("frequencyHz")
                require(frequencyHz > 0) { "EQ frequency must be positive." }
                val gainDb = rawItem.requiredFiniteDouble("gainDb", -100.0..100.0)
                put(frequencyHz, gainDb.toFloat())
            }
        }
    }
}

internal fun requireSupportedUri(raw: String) {
    val uri = runCatching { URI(raw) }.getOrNull()
    require(uri != null && uri.scheme?.lowercase() in setOf("file", "content", "http", "https")) {
        "Invalid or unsupported URI."
    }
    if (uri.scheme.equals("http", ignoreCase = true) || uri.scheme.equals("https", ignoreCase = true)) {
        require(!uri.host.isNullOrBlank()) { "Network URI is missing a host." }
    }
}

private fun Map<*, *>.requiredValue(key: String): Any {
    require(containsKey(key) && this[key] != null) { "Missing argument: $key" }
    return this[key]!!
}

private fun Map<*, *>.requiredString(key: String): String {
    val value = requiredValue(key)
    require(value is String && value.isNotBlank()) { "Invalid string argument: $key" }
    return value.trim()
}

private fun Map<*, *>.optionalString(key: String): String? {
    val value = this[key] ?: return null
    require(value is String) { "Invalid string argument: $key" }
    return value
}

private fun Map<*, *>.requiredNullableString(key: String): String? {
    require(containsKey(key)) { "Missing argument: $key" }
    return optionalString(key)
}

private fun Map<*, *>.requiredBoolean(key: String): Boolean {
    val value = requiredValue(key)
    require(value is Boolean) { "Invalid boolean argument: $key" }
    return value
}

private fun Map<*, *>.optionalBoolean(key: String): Boolean? {
    val value = this[key] ?: return null
    require(value is Boolean) { "Invalid boolean argument: $key" }
    return value
}

private fun Map<*, *>.requiredMap(key: String): Map<*, *> {
    val value = requiredValue(key)
    require(value is Map<*, *>) { "Invalid map argument: $key" }
    return value
}

private fun Map<*, *>.requiredList(key: String): List<*> {
    val value = requiredValue(key)
    require(value is List<*>) { "Invalid list argument: $key" }
    return value
}

private fun Map<*, *>.requiredLong(key: String, minimum: Long): Long {
    val value = requiredValue(key)
    require(value is Number) { "Invalid numeric argument: $key" }
    val doubleValue = value.toDouble()
    require(doubleValue.isFinite() && doubleValue % 1.0 == 0.0) {
        "Numeric argument must be an integer: $key"
    }
    require(doubleValue >= Long.MIN_VALUE.toDouble() && doubleValue < Long.MAX_VALUE.toDouble()) {
        "Numeric argument is outside the long range: $key"
    }
    val converted = value.toLong()
    require(converted >= minimum) { "Numeric argument is outside the allowed range: $key" }
    return converted
}

private fun Map<*, *>.requiredInt(key: String): Int {
    val value = requiredLong(key, Int.MIN_VALUE.toLong())
    require(value <= Int.MAX_VALUE) { "Numeric argument is outside the integer range: $key" }
    return value.toInt()
}

private fun Map<*, *>.optionalInt(key: String): Int? {
    if (!containsKey(key) || this[key] == null) return null
    return requiredInt(key)
}

private fun Map<*, *>.requiredFiniteDouble(key: String, range: ClosedRange<Double>): Double {
    val value = requiredValue(key)
    require(value is Number) { "Invalid numeric argument: $key" }
    val converted = value.toDouble()
    require(converted.isFinite() && converted in range) {
        "Numeric argument is outside the allowed range: $key"
    }
    return converted
}

private fun Map<String, Any?>.requiredUri(key: String): String =
    requiredString(key).also(::requireSupportedUri)
