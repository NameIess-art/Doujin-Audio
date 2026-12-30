@file:androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])

package com.doujin.audio.player.session

import com.doujin.audio.player.common.NATIVE_PLAYBACK_SPEED_MAX
import com.doujin.audio.player.common.NATIVE_PLAYBACK_SPEED_MIN
import com.doujin.audio.player.common.NativePrepareSessionArguments
import com.doujin.audio.player.common.NativeRepeatOneArguments
import com.doujin.audio.player.common.isNativePlaybackNetworkUri
import com.doujin.audio.player.effects.*
import com.doujin.audio.player.notification.PausedNotificationSession

import android.os.SystemClock
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.ShuffleOrder
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlin.random.Random

internal data class NativeMediaItemDescriptor(
    val path: String,
    val uri: String,
    val title: String,
    val subtitle: String?,
    val artUri: String?,
    val candidateUris: List<String> = emptyList(),
    val usageDescriptor: Map<String, Any?>? = null,
    val clipStartMs: Long = 0L,
    val clipEndMs: Long? = null,
    val httpHeaders: Map<String, String> = emptyMap(),
    val playOnceBeforeQueue: Boolean = false
) {
    fun withPlaybackCandidateUris(candidates: List<String>): NativeMediaItemDescriptor {
        val ordered = LinkedHashSet<String>()
        ordered += uri
        ordered += candidates
        return copy(candidateUris = ordered.toList())
    }
}

internal data class NativeAudioEffects(
    val skipSilenceEnabled: Boolean = false,
    val noiseReductionEnabled: Boolean = false,
    val eqEnabled: Boolean = false,
    val eqPresetId: String? = null,
    val eqBandLevels: Map<Int, Float> = emptyMap(),
    val channelSwapEnabled: Boolean = false,
    val volumeNormalizationEnabled: Boolean = false,
    val panning: Float = 0f,
    val frontBack: Float = 0f,
    val pitch: Float = 1f,
    val stereoWidth: Float = 1f,
    val peakLimiterEnabled: Boolean = false,
    val autoOrbitEnabled: Boolean = false,
    val autoOrbitSpeed: Float = 1f
)

internal const val NOISE_REDUCTION_LOW_RUMBLE_CUTOFF_HZ = 90
internal const val NOISE_REDUCTION_HIGH_HISS_CUTOFF_HZ = 10000
internal const val NOISE_REDUCTION_LOW_GAIN_DB = -1.5f
internal const val NOISE_REDUCTION_HIGH_GAIN_DB = -1.25f
internal const val VOLUME_NORMALIZATION_MBC_RATIO = 2.0f
internal const val VOLUME_NORMALIZATION_MBC_THRESHOLD_DB = -12f
internal const val VOLUME_NORMALIZATION_LIMITER_THRESHOLD_DB = -2f
internal const val VOLUME_NORMALIZATION_OUTPUT_GAIN_DB = 0f
internal const val STRICT_SKIP_SILENCE_MIN_DURATION_US = 250_000L
internal const val STRICT_SKIP_SILENCE_THRESHOLD_LEVEL: Short = 32

internal fun shouldSyncAudioSessionState(
    lastSyncedAudioSessionId: Int,
    audioSessionId: Int
): Boolean =
    audioSessionId != C.AUDIO_SESSION_ID_UNSET &&
        audioSessionId != lastSyncedAudioSessionId

internal fun shouldIncludeInProgressHeartbeat(
    isPlaying: Boolean,
    playWhenReady: Boolean
): Boolean = isPlaying || playWhenReady

internal data class NativePlaybackProgressUpdate(
    val sessionId: String,
    val positionMs: Long,
    val bufferedPositionMs: Long,
    val durationMs: Long?,
    val nativeElapsedRealtimeMs: Long
) {
    fun toMap(): Map<String, Any?> = mapOf(
        "sessionId" to sessionId,
        "positionMs" to positionMs,
        "bufferedPositionMs" to bufferedPositionMs,
        "durationMs" to durationMs,
        "nativeElapsedRealtimeMs" to nativeElapsedRealtimeMs
    )
}

internal data class NativePlaybackProgressAnchor(
    val sessionId: String,
    val positionMs: Long,
    val bufferedPositionMs: Long,
    val durationMs: Long?,
    val capturedElapsedRealtimeMs: Long,
    val speed: Float,
    val isPlaying: Boolean,
    val playWhenReady: Boolean
) {
    fun updateAt(nowElapsedRealtimeMs: Long): NativePlaybackProgressUpdate? {
        if (!shouldIncludeInProgressHeartbeat(isPlaying, playWhenReady)) return null
        val elapsedMs = (nowElapsedRealtimeMs - capturedElapsedRealtimeMs).coerceAtLeast(0L)
        val advancedPositionMs = if (isPlaying) {
            positionMs + (elapsedMs * speed.coerceAtLeast(0f)).roundToLong()
        } else {
            positionMs
        }
        val clampedPositionMs = durationMs?.let { duration ->
            advancedPositionMs.coerceIn(0L, duration.coerceAtLeast(0L))
        } ?: advancedPositionMs.coerceAtLeast(0L)
        val clampedBufferedPositionMs = durationMs?.let { duration ->
            bufferedPositionMs.coerceIn(0L, duration.coerceAtLeast(0L))
        } ?: bufferedPositionMs.coerceAtLeast(0L)
        return NativePlaybackProgressUpdate(
            sessionId = sessionId,
            positionMs = clampedPositionMs,
            bufferedPositionMs = clampedBufferedPositionMs,
            durationMs = durationMs,
            nativeElapsedRealtimeMs = nowElapsedRealtimeMs
        )
    }
}

internal fun buildNativePlaybackProgressEvent(
    anchors: List<NativePlaybackProgressAnchor>,
    nowElapsedRealtimeMs: Long
): Map<String, Any?>? {
    val updates = anchors.mapNotNull { it.updateAt(nowElapsedRealtimeMs)?.toMap() }
    if (updates.isEmpty()) return null
    return mapOf(
        "eventType" to "progress",
        "nativeElapsedRealtimeMs" to nowElapsedRealtimeMs,
        "updates" to updates
    )
}

internal class NativePlaybackSession(
    val sessionId: String,
    private val createPlayer: (String, Array<AudioProcessor>) -> ExoPlayer,
    private val logWarn: (String, NativePlaybackSession, RuntimeException) -> Unit,
    private val elapsedRealtimeMs: () -> Long = SystemClock::elapsedRealtime,
    loadSpatialResponses: (() -> StereoSpatialResponses)? = null
) : NativePlaybackSessionSnapshotSource {
    private val audioEffects = NativeSessionAudioEffectsRuntime(loadSpatialResponses) { message, error ->
        logWarn(message, this, error)
    }
    private var lastSyncedAudioSessionId: Int = C.AUDIO_SESSION_ID_UNSET
    private var _player: ExoPlayer? = null
    var path: String? = null
    var uri: String? = null
    var title: String = "Audio"
    var subtitle: String? = null
    var artUri: String? = null
    var volume: Float = 1f
    var fadeMultiplier: Float = 1f
    var stopAfterCurrentTrack: Boolean = false
    var timerStopAfterCurrentTrack: Boolean = false
    var stoppedAtTrackBoundary: Boolean = false

    fun syncPauseAtTrackEnd() {
        _player?.pauseAtEndOfMediaItems = stopAfterCurrentTrack || timerStopAfterCurrentTrack
    }
    var focusDuckMultiplier: Float = 1f
        private set
    var speed: Float = 1f
    private var temporarySpeed: Float? = null
    var isTemporary: Boolean = false
    var definitionRevision: Long = NativePlaybackStateStore.sessionRevision(sessionId)
    var repeatOne: Boolean = false
    var repeatAll: Boolean = false
    var shuffleModeEnabled: Boolean = false
    private var queue: List<NativeMediaItemDescriptor> = emptyList()
    private var queueStructure = NativePlaybackQueue(emptyList())
    private var currentQueueIndex = 0
    private var discardedQueuePrefix = false
    private val artworkOverrides = mutableMapOf<String, String?>()
    var channelSwapEnabled: Boolean
        get() = audioEffects.channelSwapEnabled
        set(value) {
            audioEffects.channelSwapEnabled = value
        }
    var skipSilenceEnabled: Boolean
        get() = audioEffects.skipSilenceEnabled
        set(value) {
            audioEffects.skipSilenceEnabled = value
        }
    var noiseReductionEnabled: Boolean
        get() = audioEffects.noiseReductionEnabled
        set(value) {
            audioEffects.noiseReductionEnabled = value
        }
    var eqEnabled: Boolean
        get() = audioEffects.eqEnabled
        set(value) {
            audioEffects.eqEnabled = value
        }
    var eqPresetId: String?
        get() = audioEffects.eqPresetId
        set(value) {
            audioEffects.eqPresetId = value
        }
    var eqBandLevels: Map<Int, Float>
        get() = audioEffects.eqBandLevels
        set(value) {
            audioEffects.eqBandLevels = value
        }
    var volumeNormalizationEnabled: Boolean
        get() = audioEffects.volumeNormalizationEnabled
        set(value) {
            audioEffects.volumeNormalizationEnabled = value
        }
    var panning: Float
        get() = audioEffects.panning
        set(value) {
            audioEffects.panning = value
        }
    var lastPositionMs: Long = 0L
    var lastDurationMs: Long? = null
    var lastBufferedPositionMs: Long = 0L
    var lastIsPlaying: Boolean = false
    var lastPlayWhenReady: Boolean = false
    var lastPlaybackState: String = "idle"
    private var releasedPlayerError: String? = null
    var transportCommandId: Long = 0L
    var queueRevision: Long = 0L
    private var lastPublishedSnapshot: Map<String, Any?>? = null
    private var usageItemDescriptor: NativeMediaItemDescriptor? = null
    private var usageItemFields: Map<String, Any?>? = null
    @Volatile
    private var progressAnchor = NativePlaybackProgressAnchor(
        sessionId = sessionId,
        positionMs = 0L,
        bufferedPositionMs = 0L,
        durationMs = null,
        capturedElapsedRealtimeMs = elapsedRealtimeMs(),
        speed = 1f,
        isPlaying = false,
        playWhenReady = false
    )

    fun hasPlayer(): Boolean = _player != null

    fun playerOrNull(): ExoPlayer? = _player

    val queueIndex: Int
        get() = (_player?.currentMediaItemIndex ?: currentQueueIndexFor(queue)).coerceAtLeast(0)

    val requiresNetworkWakeLock: Boolean
        get() = queueStructure.wakeMode == C.WAKE_MODE_NETWORK || isNativePlaybackNetworkUri(uri)

    fun ensurePlayer(): ExoPlayer {
        _player?.let { return it }
        val p = createPlayer(
            sessionId,
            audioProcessors()
        )
        _player = p
        syncPauseAtTrackEnd()

        val descriptors = queue.takeIf { it.isNotEmpty() } ?: uri?.let(::singleItemQueue)
        if (!descriptors.isNullOrEmpty()) {
            if (queue.isEmpty()) {
                queue = descriptors
                queueStructure = NativePlaybackQueue(descriptors)
            }
            p.setMediaItems(
                queueStructure.mediaItems,
                currentQueueIndexFor(descriptors),
                lastPositionMs
            )
            applyPlayerSettings(p)
            p.playWhenReady = lastPlayWhenReady
            p.prepare()
        }

        return p
    }

    fun isPlaying(): Boolean = _player?.isPlaying ?: lastIsPlaying

    fun pauseForAudioDeviceDisconnect() {
        _player?.let { player ->
            player.pause()
            player.playWhenReady = false
            capturePlayerState(player)
        }
        lastIsPlaying = false
        lastPlayWhenReady = false
        refreshProgressAnchor()
    }

    fun seekTo(positionMs: Long) {
        val nonNegativePositionMs = positionMs.coerceAtLeast(0L)
        val p = _player
        if (p != null) {
            p.seekTo(nonNegativePositionMs)
            return
        }
        val targetPositionMs = lastDurationMs?.let { durationMs ->
            nonNegativePositionMs.coerceAtMost(durationMs.coerceAtLeast(0L))
        } ?: nonNegativePositionMs
        lastPositionMs = targetPositionMs
        lastBufferedPositionMs = maxOf(lastBufferedPositionMs, targetPositionMs)
    }

    private fun singleItemQueue(currentUri: String) = listOf(
        NativeMediaItemDescriptor(path ?: currentUri, currentUri, title, subtitle, artUri)
    )

    private fun capturePlayerState(p: ExoPlayer) {
        lastPositionMs = p.currentPosition.coerceAtLeast(0L)
        lastDurationMs = durationOrNull(p.duration)
        lastBufferedPositionMs = p.bufferedPosition.coerceAtLeast(0L)
        lastIsPlaying = p.isPlaying
        lastPlayWhenReady = p.playWhenReady
        lastPlaybackState = p.playbackStateName()
    }

    fun releasePlayer() {
        cancelAbLoopMessage()
        _player?.let { p ->
            capturePlayerState(p)
            releasedPlayerError = p.playerError?.message
            syncCurrentMediaItemFromPlayer()
            p.release()
        }
        audioEffects.release()
        lastSyncedAudioSessionId = C.AUDIO_SESSION_ID_UNSET
        _player = null
        temporarySpeed = null
    }

    private var abLoopStartMs: Long? = null
    private var abLoopEndMs: Long? = null
    private var abLoopMessage: androidx.media3.exoplayer.PlayerMessage? = null
    private var abLoopGeneration: Int = 0

    fun setAbLoop(startMs: Long?, endMs: Long?): Boolean {
        abLoopGeneration++
        cancelAbLoopMessage()
        if (startMs == null || endMs == null || endMs <= startMs || startMs < 0L) {
            abLoopStartMs = null
            abLoopEndMs = null
            return true
        }
        abLoopStartMs = startMs
        abLoopEndMs = endMs
        scheduleAbLoopMessage()
        return _player != null
    }

    private fun cancelAbLoopMessage() {
        val existing = abLoopMessage ?: return
        abLoopMessage = null
        runCatching { existing.cancel() }
    }

    private fun scheduleAbLoopMessage() {
        val player = _player ?: return
        val start = abLoopStartMs ?: return
        val end = abLoopEndMs ?: return
        if (end <= start) return
        val generation = abLoopGeneration
        cancelAbLoopMessage()
        abLoopMessage = player.createMessage { _, _ ->
            if (abLoopGeneration != generation) return@createMessage
            val livePlayer = _player ?: return@createMessage
            val liveStart = abLoopStartMs ?: return@createMessage
            val liveEnd = abLoopEndMs ?: return@createMessage
            if (liveEnd > liveStart) {
                livePlayer.seekTo(liveStart)
                refreshProgressAnchor()
            }
        }
            .setLooper(player.applicationLooper)
            .setPosition(end)
            .setDeleteAfterDelivery(false)
            .send()
    }

    fun matchesReusableQueueItem(index: Int, uri: String, explicitPath: String?): Boolean {
        val player = _player ?: return false
        if (index !in queue.indices || index !in 0 until player.mediaItemCount) return false
        val item = queue[index]
        if (item.uri != uri) return false
        if (explicitPath != null && item.path != explicitPath) return false
        return true
    }

    private fun selectItem(index: Int, item: NativeMediaItemDescriptor) {
        currentQueueIndex = index
        path = item.path
        uri = item.uri
        title = item.title
        subtitle = item.subtitle
        artUri = item.artUri
    }

    fun jumpInExistingQueue(args: NativePrepareSessionArguments) {
        val p = checkNotNull(_player) { "Cannot reuse queue without an active player." }
        isTemporary = args.isTemporary
        audioEffects.apply(args.audioEffects)
        val targetIndex = args.queueStartIndex.coerceIn(0, queue.lastIndex)
        val target = queue[targetIndex]
        val targetPositionMs = args.startPositionMs.coerceAtLeast(0L)
        selectItem(targetIndex, target)
        lastPositionMs = targetPositionMs
        lastBufferedPositionMs = targetPositionMs
        lastDurationMs = null
        volume = PlaybackVolumeMapper.normalize(args.volume)
        speed = normalizeSpeed(args.speed)
        repeatOne = args.repeatOne
        repeatAll = args.repeatAll
        shuffleModeEnabled = args.shuffle
        lastPlayWhenReady = args.autoPlay

        syncPauseAtTrackEnd()
        applyVolumeToPlayer(p)
        applySpeedToPlayer(p)
        applyAudioEffectsToPlayer(p)
        applyQueuePlaybackMode(p)
        if (!args.autoPlay) {
            p.playWhenReady = false
        }
        p.seekTo(targetIndex, targetPositionMs)
        if (p.playbackState == Player.STATE_IDLE ||
            p.playbackState == Player.STATE_ENDED ||
            p.playerError != null
        ) {
            p.prepare()
        }
        syncCurrentMediaItemFromPlayer()
    }

    fun configure(args: NativePrepareSessionArguments) {
        isTemporary = args.isTemporary
        applyAudioEffects(args.audioEffects)
        val queue = args.playbackQueue()
        configure(
            descriptor = queue[args.queueStartIndex],
            queue = queue,
            queueStartIndex = args.queueStartIndex,
            startPositionMs = args.startPositionMs,
            volume = args.volume,
            speed = args.speed,
            repeatOne = args.repeatOne,
            repeatAll = args.repeatAll,
            shuffleModeEnabled = args.shuffle,
            autoPlay = false,
            deferPlayerCreation = args.deferPlayerCreation,
            preparedQueue = args.preparedQueue
        )
        definitionRevision = NativePlaybackStateStore.invalidateSession(sessionId)
    }

    fun setRepeatOne(args: NativeRepeatOneArguments) {
        repeatOne = args.repeatOne
        if (args.queue.isNotEmpty()) {
            updateQueue(
                queue = args.queue,
                queueStartIndex = args.queueStartIndex,
                repeatOne = args.repeatOne,
                repeatAll = args.repeatAll,
                shuffleModeEnabled = args.shuffle,
                preparedQueue = args.preparedQueue
            )
        } else {
            repeatAll = args.repeatAll
            shuffleModeEnabled = args.shuffle
            playerOrNull()?.let(::applyQueuePlaybackMode)
        }
    }

    fun configure(
        descriptor: NativeMediaItemDescriptor,
        queue: List<NativeMediaItemDescriptor>,
        queueStartIndex: Int,
        startPositionMs: Long,
        volume: Float,
        speed: Float,
        repeatOne: Boolean,
        repeatAll: Boolean,
        shuffleModeEnabled: Boolean,
        autoPlay: Boolean,
        deferPlayerCreation: Boolean = false,
        preparedQueue: NativePlaybackQueue? = null,
        discardedQueuePrefix: Boolean = false
    ) {
        val descriptors = queue.ifEmpty { listOf(descriptor) }
        releasedPlayerError = null
        if (descriptors !== this.queue) {
            queueStructure = preparedQueue ?: NativePlaybackQueue(descriptors)
        }
        this.queue = descriptors
        this.discardedQueuePrefix = discardedQueuePrefix
        this.artworkOverrides.clear()
        selectItem(queueStartIndex.coerceIn(0, descriptors.lastIndex), descriptor)
        this.lastPositionMs = startPositionMs.coerceAtLeast(0L)
        this.lastBufferedPositionMs = this.lastPositionMs
        this.lastDurationMs = null
        this.volume = PlaybackVolumeMapper.normalize(volume)
        this.speed = normalizeSpeed(speed)
        this.repeatOne = repeatOne
        this.repeatAll = repeatAll
        this.shuffleModeEnabled = shuffleModeEnabled
        this.lastPlayWhenReady = autoPlay
        applyChannelMap()

        if (!shouldCreatePlayerForConfiguration(deferPlayerCreation, hasPlayer())) {
            lastIsPlaying = false
            lastPlaybackState = "idle"
            return
        }

        val p = playerOrNull() ?: createPlayer(
            sessionId,
            audioProcessors()
        ).also { _player = it }
        syncPauseAtTrackEnd()
        p.setMediaItems(
            queueStructure.mediaItems,
            queueStartIndex.coerceIn(0, this.queue.lastIndex),
            startPositionMs.coerceAtLeast(0L)
        )
        applyPlayerSettings(p)
        p.playWhenReady = autoPlay
        p.prepare()
        syncCurrentMediaItemFromPlayer()
    }

    private fun applyPlayerSettings(p: ExoPlayer) {
        applyVolumeToPlayer(p)
        applySpeedToPlayer(p)
        applyAudioEffectsToPlayer(p)
        applyWakeModeToPlayer(p)
        applyQueuePlaybackMode(p)
    }

    fun applyChannelMap() {
        audioEffects.applyChannelMap()
    }

    fun applyVolume(volume: Float) {
        this.volume = PlaybackVolumeMapper.normalize(volume)
        playerOrNull()?.let(::applyVolumeToPlayer)
    }

    fun applyFadeMultiplier(multiplier: Float) {
        this.fadeMultiplier = multiplier.coerceIn(0f, 1f)
        playerOrNull()?.let(::applyEffectiveVolumeToPlayer)
    }

    fun applyFocusDuckMultiplier(multiplier: Float) {
        focusDuckMultiplier = multiplier.coerceIn(0f, 1f)
        playerOrNull()?.let(::applyEffectiveVolumeToPlayer)
    }

    fun applySpeed(speed: Float) {
        this.speed = normalizeSpeed(speed)
        playerOrNull()?.let(::applySpeedToPlayer)
    }

    fun applyTemporarySpeed(speed: Float?) {
        temporarySpeed = speed?.let(::normalizeSpeed)
        playerOrNull()?.let(::applySpeedToPlayer)
    }

    fun applyAudioEffects(effects: NativeAudioEffects) {
        audioEffects.apply(effects)
        playerOrNull()?.let(::applyAudioEffectsToPlayer)
    }

    private fun applyVolumeToPlayer(player: ExoPlayer) {
        volume = PlaybackVolumeMapper.normalize(volume)
        applyEffectiveVolumeToPlayer(player)
        audioEffects.syncLoudnessEnhancer(player.audioSessionId, volume)
    }

    internal var softTransitionMultiplier: Float = 1f
        private set

    fun applyPlayMultipliers(initialFade: Float, softTransition: Boolean, immediateRecovery: Boolean) {
        fadeMultiplier = initialFade
        applySoftTransitionMultiplier(if (softTransition && !immediateRecovery) 0.15f else 1f)
    }

    fun applySoftTransitionMultiplier(multiplier: Float) {
        softTransitionMultiplier = multiplier.coerceIn(0f, 1f)
        playerOrNull()?.let(::applyEffectiveVolumeToPlayer)
    }

    private fun applyEffectiveVolumeToPlayer(player: ExoPlayer) {
        player.volume = effectiveNativePlaybackVolume(
            playerVolume = PlaybackVolumeMapper.playerVolume(volume),
            fadeMultiplier = (fadeMultiplier * softTransitionMultiplier).coerceIn(0f, 1f),
            focusDuckMultiplier = focusDuckMultiplier
        )
    }

    private fun applySpeedToPlayer(player: ExoPlayer) {
        val pitch = audioEffects.pitch.takeIf { it.isFinite() }?.coerceIn(0.5f, 2.0f) ?: 1f
        player.playbackParameters = PlaybackParameters(effectiveSpeed(), pitch)
    }

    private fun effectiveSpeed(): Float = temporarySpeed ?: normalizeSpeed(speed)

    private fun applyWakeModeToPlayer(player: ExoPlayer) {
        player.setWakeMode(queueStructure.wakeMode)
    }

    fun markTrackStopBoundary() {
        stoppedAtTrackBoundary = stoppedAtTrackBoundary ||
            stopAfterCurrentTrack || timerStopAfterCurrentTrack
        stopAfterCurrentTrack = false
        syncPauseAtTrackEnd()
    }

    fun hasPreviousMediaItem(): Boolean {
        val player = _player
        if (player != null) return player.hasPreviousMediaItem()
        return queue.size > 1 && (repeatAll || currentQueueIndex > 0)
    }

    fun hasNextMediaItem(): Boolean {
        val player = _player
        if (player != null) return player.hasNextMediaItem()
        return queue.size > 1 && (repeatAll || currentQueueIndex < queue.lastIndex)
    }

    fun hasArtworkOverrideFor(mediaId: String?): Boolean =
        mediaId != null && artworkOverrides.containsKey(mediaId)

    fun artworkOverrideFor(mediaId: String?): String? =
        mediaId?.let(artworkOverrides::get)

    fun artworkHttpHeadersForOrigin(
        origin: String,
        originOf: (String?) -> String?
    ): Map<String, String> {
        val current = queue.getOrNull(currentQueueIndex)
        if (current != null &&
            current.httpHeaders.isNotEmpty() &&
            originOf(current.uri) == origin
        ) {
            return current.httpHeaders
        }
        return queue.firstOrNull { item ->
            item.httpHeaders.isNotEmpty() && originOf(item.uri) == origin
        }?.httpHeaders.orEmpty()
    }

    fun updateArtwork(targetPath: String, nextArtUri: String?): Boolean {
        val normalized = nextArtUri?.trim()?.takeIf(String::isNotEmpty)
        var changed = false
        val updatedQueue = queueStructure.withUpdatedArtwork(targetPath, normalized)
        if (updatedQueue !== queueStructure) {
            queueStructure = updatedQueue
            queue = updatedQueue.descriptors
            changed = true
        }
        val hadOverride = artworkOverrides.containsKey(targetPath)
        val previousOverride = artworkOverrides[targetPath]
        if (!hadOverride || previousOverride != normalized) {
            artworkOverrides[targetPath] = normalized
        }
        if (path == targetPath && artUri != normalized) {
            artUri = normalized
            changed = true
        }
        return changed
    }

    fun stepQueueWithoutPlayer(forward: Boolean): Boolean {
        if (queue.size <= 1) return false
        val index = currentQueueIndexFor(queue)
        val nextIndex = if (forward) {
            when {
                index < queue.lastIndex -> index + 1
                repeatAll -> 0
                else -> return false
            }
        } else {
            when {
                index > 0 -> index - 1
                repeatAll -> queue.lastIndex
                else -> return false
            }
        }
        val target = queue[nextIndex]
        currentQueueIndex = nextIndex
        path = target.path
        uri = target.uri
        title = target.title
        subtitle = target.subtitle
        artUri = if (artworkOverrides.containsKey(target.path)) {
            artworkOverrides[target.path]
        } else {
            target.artUri
        }
        lastPositionMs = 0L
        lastBufferedPositionMs = 0L
        lastDurationMs = null
        return true
    }

    fun pausedNotificationSnapshot(): PausedNotificationSession {
        val p = _player
        if (p != null) {
            syncCurrentMediaItemFromPlayer()
        }
        val positionMs = p?.currentPosition?.coerceAtLeast(0L) ?: lastPositionMs
        val durationMs = p?.let { durationOrNull(it.duration) } ?: lastDurationMs
        return PausedNotificationSession(
            sessionId = sessionId,
            path = path,
            title = title,
            subtitle = subtitle,
            artUri = artUri,
            hasPrevious = hasPreviousMediaItem(),
            hasNext = hasNextMediaItem(),
            positionMs = positionMs,
            durationMs = durationMs
        )
    }

    private fun applyAudioEffectsToPlayer(player: ExoPlayer) {
        audioEffects.applyToPlayer(player)
        applySpeedToPlayer(player)
        if (abLoopStartMs != null && abLoopEndMs != null && abLoopMessage == null) {
            scheduleAbLoopMessage()
        }
    }

    private fun audioProcessors(): Array<AudioProcessor> {
        return audioEffects.audioProcessors()
    }

    fun onAudioSessionIdChanged(audioSessionId: Int) {
        if (!shouldSyncAudioSessionState(lastSyncedAudioSessionId, audioSessionId)) return
        lastSyncedAudioSessionId = audioSessionId
        audioEffects.syncAudioSession(audioSessionId, volume)
    }

    fun updateQueue(
        queue: List<NativeMediaItemDescriptor>,
        queueStartIndex: Int,
        repeatOne: Boolean,
        repeatAll: Boolean,
        shuffleModeEnabled: Boolean,
        preparedQueue: NativePlaybackQueue? = null
    ) {
        if (queue.isEmpty()) return
        val clampedStartIndex = queueStartIndex.coerceIn(0, queue.lastIndex)
        val selected = queue[clampedStartIndex]
        val p = _player
        val activePlayer = p?.takeIf { canUpdateQueueInPlace(it, selected) }
        if (activePlayer != null) {
            val structure = preparedQueue ?: NativePlaybackQueue(queue)
            val items = structure.mediaItems
            if (items.size == queue.size && clampedStartIndex in items.indices) {
                applyInPlaceQueueUpdate(
                    activePlayer, queue, clampedStartIndex, selected, repeatOne, repeatAll,
                    shuffleModeEnabled, structure
                )
                return
            }
        }
        val currentPositionMs = if (activePlayer != null || selected.path == path) {
            p?.currentPosition?.coerceAtLeast(0L) ?: lastPositionMs
        } else 0L
        val shouldResume = p?.let { it.playWhenReady || it.isPlaying } ?: lastPlayWhenReady
        configure(
            descriptor = selected,
            queue = queue,
            queueStartIndex = clampedStartIndex,
            startPositionMs = currentPositionMs,
            volume = volume,
            speed = speed,
            repeatOne = repeatOne,
            repeatAll = repeatAll,
            shuffleModeEnabled = shuffleModeEnabled,
            autoPlay = shouldResume,
            deferPlayerCreation = !hasPlayer(),
            preparedQueue = preparedQueue
        )
    }

    private fun canUpdateQueueInPlace(
        player: ExoPlayer,
        selected: NativeMediaItemDescriptor
    ): Boolean {
        if (player.playbackState == Player.STATE_IDLE || player.playerError != null) {
            return false
        }
        val activeIndex = player.currentMediaItemIndex
        if (player.mediaItemCount != queue.size || activeIndex !in queue.indices) return false
        if (player.currentMediaItem?.mediaId != selected.path) return false
        val currentDescriptor = queue.getOrNull(activeIndex) ?: return false
        return currentDescriptor.path == selected.path &&
            currentDescriptor.uri == selected.uri &&
            currentDescriptor.clipStartMs == selected.clipStartMs &&
            currentDescriptor.clipEndMs == selected.clipEndMs &&
            currentDescriptor.httpHeaders == selected.httpHeaders
    }

    private fun applyInPlaceQueueUpdate(
        player: ExoPlayer,
        queue: List<NativeMediaItemDescriptor>,
        queueStartIndex: Int,
        selected: NativeMediaItemDescriptor,
        repeatOne: Boolean,
        repeatAll: Boolean,
        shuffleModeEnabled: Boolean,
        nextQueueStructure: NativePlaybackQueue
    ) {
        val nextItems = nextQueueStructure.mediaItems
        val previousQueue = this.queue
        val activeIndex = player.currentMediaItemIndex
        this.queue = queue
        this.queueStructure = nextQueueStructure
        this.discardedQueuePrefix = false
        selectItem(queueStartIndex, selected)
        this.repeatOne = repeatOne
        this.repeatAll = repeatAll
        this.shuffleModeEnabled = shuffleModeEnabled

        // The active entry is the anchor. Apply the right side first so changing
        // the left side cannot shift any of the indices in this first edit.
        applyQueueEdit(
            player,
            previousQueue.subList(activeIndex + 1, previousQueue.size),
            queue.subList(queueStartIndex + 1, queue.size),
            previousOffset = activeIndex + 1,
            nextOffset = queueStartIndex + 1,
            nextItems = nextItems
        )
        applyQueueEdit(
            player,
            previousQueue.subList(0, activeIndex),
            queue.subList(0, queueStartIndex),
            previousOffset = 0,
            nextOffset = 0,
            nextItems = nextItems
        )

        val nextActiveItem = nextItems[queueStartIndex]
        val currentActiveItem = player.currentMediaItem
        if (currentActiveItem == null ||
            currentActiveItem.mediaMetadata != nextActiveItem.mediaMetadata ||
            currentActiveItem.localConfiguration?.tag != nextActiveItem.localConfiguration?.tag
        ) {
            player.replaceMediaItem(queueStartIndex, nextActiveItem)
        }

        applyWakeModeToPlayer(player)
        applyQueuePlaybackMode(player)
    }

    private fun applyQueueEdit(
        player: ExoPlayer,
        previous: List<NativeMediaItemDescriptor>,
        next: List<NativeMediaItemDescriptor>,
        previousOffset: Int,
        nextOffset: Int,
        nextItems: List<MediaItem>
    ) {
        when (val edit = planNativePlaybackQueueEdit(previous, next)) {
            null -> Unit
            is NativePlaybackQueueEdit.Move ->
                player.moveMediaItem(previousOffset + edit.from, previousOffset + edit.to)
            is NativePlaybackQueueEdit.Replace -> player.replaceMediaItems(
                previousOffset + edit.start,
                previousOffset + edit.previousEnd,
                nextItems.subList(nextOffset + edit.start, nextOffset + edit.nextEnd)
            )
        }
    }

    fun clearQueue() {
        releasePlayer()
        releasedPlayerError = null
        queue = emptyList()
        queueStructure = NativePlaybackQueue(queue)
        currentQueueIndex = 0
        discardedQueuePrefix = false
        path = null
        uri = null
        subtitle = null
        artUri = null
        lastPositionMs = 0L
        lastBufferedPositionMs = 0L
        lastDurationMs = null
        lastIsPlaying = false
        lastPlayWhenReady = false
        lastPlaybackState = "idle"
    }

    override fun shouldPublishSnapshot(
        snapshot: Map<String, Any?>,
        includePositionChange: Boolean
    ): Boolean {
        val previous = lastPublishedSnapshot
        if (previous != null) {
            val unchanged = if (includePositionChange) {
                previous == snapshot
            } else {
                snapshotsEquivalentIgnoringProgress(previous, snapshot)
            }
            if (unchanged) return false
        }
        lastPublishedSnapshot = snapshot
        return true
    }

    fun reprepareCurrentMediaItem(
        preparedQueue: NativePlaybackQueue? = null,
        rebuildPlayer: Boolean = false,
        beforeReleasePlayer: (() -> Unit)? = null,
        seekPositionMs: Long? = null
    ) {
        val currentUri = uri ?: return
        val p = _player
        val currentPositionMs = seekPositionMs ?: p?.currentPosition?.coerceAtLeast(0L) ?: lastPositionMs
        val shouldResume = p?.let { it.playWhenReady || it.isPlaying } ?: lastPlayWhenReady
        val descriptors = preparedQueue?.descriptors ?: queue.takeIf { it.isNotEmpty() }
            ?: singleItemQueue(currentUri)
        val currentIndex = p?.currentMediaItemIndex ?: currentQueueIndexFor(descriptors)
        if (rebuildPlayer && p != null) {
            beforeReleasePlayer?.invoke()
            releasePlayer()
        }

        configure(
            descriptor = descriptors[currentIndex.coerceIn(0, descriptors.lastIndex)],
            queue = descriptors,
            queueStartIndex = currentIndex,
            startPositionMs = currentPositionMs,
            volume = volume,
            speed = speed,
            repeatOne = repeatOne,
            repeatAll = repeatAll,
            shuffleModeEnabled = shuffleModeEnabled,
            autoPlay = shouldResume,
            deferPlayerCreation = false,
            preparedQueue = preparedQueue,
            discardedQueuePrefix = discardedQueuePrefix
        )
    }

    fun hasAlternatePlaybackUri(): Boolean {
        val descriptor = currentQueueDescriptor() ?: return false
        return descriptor.candidateUris.distinct().size > 1
    }

    fun nextPlaybackCandidateQueue(): List<NativeMediaItemDescriptor>? {
        val descriptors = queue.takeIf { it.isNotEmpty() } ?: return null
        val currentIndex = (playerOrNull()?.currentMediaItemIndex
            ?: currentQueueIndexFor(descriptors)).coerceIn(0, descriptors.lastIndex)
        val descriptor = descriptors[currentIndex]
        val ordered = descriptor.candidateUris.distinct()
        if (ordered.size < 2) return null
        val currentUri = uri ?: descriptor.uri
        val candidateIndex = ordered.indexOf(currentUri).takeIf { it >= 0 } ?: 0
        val nextUri = ordered[(candidateIndex + 1) % ordered.size]
        if (nextUri == currentUri) return null

        val updated = descriptor.copy(uri = nextUri)
        return descriptors.toMutableList().also { it[currentIndex] = updated }
    }

    private fun currentQueueDescriptor(): NativeMediaItemDescriptor? {
        val descriptors = queue.takeIf { it.isNotEmpty() } ?: return null
        val currentIndex = (playerOrNull()?.currentMediaItemIndex
            ?: currentQueueIndexFor(descriptors)).coerceIn(0, descriptors.lastIndex)
        return descriptors[currentIndex]
    }

    fun usageItem(): Map<String, Any?>? {
        val player = _player ?: return null
        if (!player.isPlaying || player.playbackState != Player.STATE_READY) return null
        val descriptor = currentQueueDescriptor() ?: return null
        if (usageItemDescriptor !== descriptor) {
            usageItemDescriptor = descriptor
            usageItemFields = mapOf(
                "uri" to descriptor.uri,
                "path" to descriptor.path,
                "title" to descriptor.title,
                "subtitle" to descriptor.subtitle,
                "artUri" to descriptor.artUri,
                "usageDescriptor" to descriptor.usageDescriptor
            )
        }
        return usageItemFields
    }

    fun refreshProgressAnchor() {
        val p = _player
        if (p != null) {
            capturePlayerState(p)
            syncCurrentMediaItemFromPlayer()
        }
        progressAnchor = NativePlaybackProgressAnchor(
            sessionId = sessionId,
            positionMs = lastPositionMs,
            bufferedPositionMs = lastBufferedPositionMs,
            durationMs = lastDurationMs,
            capturedElapsedRealtimeMs = elapsedRealtimeMs(),
            speed = effectiveSpeed(),
            isPlaying = lastIsPlaying,
            playWhenReady = lastPlayWhenReady
        )
    }

    override fun snapshot(): Map<String, Any?> = snapshot(includeRetainedUris = false)

    fun snapshot(includeRetainedUris: Boolean): Map<String, Any?> {
        refreshProgressAnchor()
        val p = _player

        val result = mutableMapOf<String, Any?>(
            "sessionId" to sessionId,
            "path" to path,
            "uri" to uri,
            "title" to title,
            "subtitle" to subtitle,
            "artUri" to artUri,
            "playing" to lastIsPlaying,
            "playWhenReady" to lastPlayWhenReady,
            "processingState" to lastPlaybackState,
            "positionMs" to lastPositionMs,
            "durationMs" to lastDurationMs,
            "bufferedPositionMs" to lastBufferedPositionMs,
            "volume" to volume.toDouble(),
            "speed" to speed.toDouble(),
            "boostGain" to PlaybackVolumeMapper.boostGain(volume).toDouble(),
            "channelSwap" to channelSwapEnabled,
            "audioEffects" to audioEffectsSnapshot(),
            "eqCapabilities" to eqCapabilitiesSnapshot(),
            "queueIndex" to queueIndex,
            "transportCommandId" to transportCommandId,
            "stopAfterCurrentTrack" to (stopAfterCurrentTrack || timerStopAfterCurrentTrack || stoppedAtTrackBoundary),
            "queueRevision" to queueRevision,
            "error" to if (p == null) releasedPlayerError else p.playerError?.message
        )
        if (discardedQueuePrefix) result["discardedQueuePrefix"] = true
        videoDimensionsSnapshot(p)?.let { (videoWidth, videoHeight) ->
            result["videoWidth"] = videoWidth
            result["videoHeight"] = videoHeight
        }
        if (includeRetainedUris) {
            result["retainedUris"] = queueStructure.retainedUris
        }
        return result
    }

    private fun videoDimensionsSnapshot(player: ExoPlayer?): Pair<Int, Int>? {
        if (player == null) return null
        val active = player.videoSize
        if (active.width > 0 && active.height > 0) {
            val ratio = active.pixelWidthHeightRatio
                .takeIf { it.isFinite() && it > 0f } ?: 1f
            val displayWidth = (active.width * ratio).roundToInt().coerceAtLeast(1)
            return displayWidth to active.height
        }
        for (group in player.currentTracks.groups) {
            if (group.type != C.TRACK_TYPE_VIDEO) continue
            for (i in 0 until group.length) {
                if (group.isSelected && !group.isTrackSelected(i)) continue
                val format = group.getTrackFormat(i)
                if (format.width <= 0 || format.height <= 0) continue
                val ratio = format.pixelWidthHeightRatio
                    .takeIf { it.isFinite() && it > 0f } ?: 1f
                val rotated = format.rotationDegrees == 90 || format.rotationDegrees == 270
                val rawWidth = if (rotated) format.height else format.width
                val rawHeight = if (rotated) format.width else format.height
                val displayWidth = (rawWidth * ratio).roundToInt().coerceAtLeast(1)
                return displayWidth to rawHeight
            }
        }
        return null
    }

    fun progressAnchorSnapshot(): NativePlaybackProgressAnchor = progressAnchor

    override fun currentAudioSessionId(): Int {
        return playerOrNull()?.audioSessionId ?: C.AUDIO_SESSION_ID_UNSET
    }

    override fun syncAudioSessionState(audioSessionId: Int) {
        onAudioSessionIdChanged(audioSessionId)
    }

    fun storedSnapshot(): StoredNativePlaybackSession {
        val p = _player
        val currentPos = p?.currentPosition?.coerceAtLeast(0L) ?: lastPositionMs
        val isP = p?.isPlaying ?: lastIsPlaying
        val isPWR = p?.playWhenReady ?: lastPlayWhenReady
        if (p != null) {
            syncCurrentMediaItemFromPlayer()
        }

        return StoredNativePlaybackSession(
            sessionId = sessionId,
            uri = uri.orEmpty(),
            path = path ?: uri.orEmpty(),
            title = title,
            subtitle = subtitle,
            artUri = artUri,
            positionMs = currentPos,
            volume = volume,
            speed = speed,
            skipSilenceEnabled = skipSilenceEnabled,
            noiseReductionEnabled = noiseReductionEnabled,
            eqEnabled = eqEnabled,
            eqPresetId = eqPresetId,
            eqBandLevels = eqBandLevels,
            volumeNormalizationEnabled = volumeNormalizationEnabled,
            panning = panning,
            repeatOne = repeatOne,
            repeatAll = repeatAll,
            shuffleModeEnabled = shuffleModeEnabled,
            queueStartIndex = (p?.currentMediaItemIndex ?: currentQueueIndexFor(queue))
                .coerceAtLeast(0),
            queue = queueStructure.storedItems,
            channelSwapEnabled = channelSwapEnabled,
            playing = isP,
            playWhenReady = isPWR,
            isTemporary = isTemporary,
            completed = p?.let { it.playbackState == Player.STATE_ENDED } ?: (lastPlaybackState == "completed"),
            frontBack = audioEffects.frontBack,
            discardedQueuePrefix = discardedQueuePrefix,
            pitch = audioEffects.pitch,
            stereoWidth = audioEffects.stereoWidth,
            peakLimiterEnabled = audioEffects.peakLimiterEnabled,
            autoOrbitEnabled = audioEffects.autoOrbitEnabled,
            autoOrbitSpeed = audioEffects.autoOrbitSpeed
        )
    }

    fun onMediaItemTransition() {
        cancelAbLoopMessage()
        abLoopStartMs = null
        abLoopEndMs = null
        val player = _player ?: return
        val index = player.currentMediaItemIndex
        if (index in 1 until queue.size &&
            queue.first().playOnceBeforeQueue &&
            player.mediaItemCount == queue.size
        ) {
            val nextQueueStructure = queueStructure.dropFirst()
            queue = nextQueueStructure.descriptors
            queueStructure = nextQueueStructure
            discardedQueuePrefix = true
            player.removeMediaItem(0)
            applyWakeModeToPlayer(player)
            applyQueuePlaybackMode(player)
        }
        syncCurrentMediaItemFromPlayer()
    }

    fun syncCurrentMediaItemFromPlayer() {
        val player = _player ?: return
        val mediaItem = player.currentMediaItem ?: return
        currentQueueIndex = player.currentMediaItemIndex.coerceAtLeast(0)
        val metadata = mediaItem.mediaMetadata
        val resolvedPath = mediaItem.mediaId.takeIf { it.isNotBlank() }
        path = resolvedPath
        uri = mediaItem.localConfiguration?.uri?.toString() ?: uri
        title = metadata.title?.toString()?.takeIf { it.isNotBlank() } ?: title
        // The folder belongs to the queue, while System UI uses the artist field for timed cues.
        subtitle = (mediaItem.localConfiguration?.tag as? NativeMediaItemDescriptor)?.subtitle
        artUri = if (resolvedPath != null && artworkOverrides.containsKey(resolvedPath)) {
            artworkOverrides[resolvedPath]
        } else {
            metadata.artworkUri?.toString()
        }
    }

    private fun repeatModeFor(queueSize: Int): Int {
        return when {
            queue.firstOrNull()?.playOnceBeforeQueue == true -> Player.REPEAT_MODE_OFF
            repeatOne -> Player.REPEAT_MODE_ONE
            // Single-item playlists/folders with repeat-all must loop inside ExoPlayer
            // rather than hitting STATE_ENDED while the screen is off and waking Dart.
            repeatAll && queueSize > 0 -> Player.REPEAT_MODE_ALL
            else -> Player.REPEAT_MODE_OFF
        }
    }

    fun currentRepeatMode(): Int = repeatModeFor(queue.size)

    fun currentShuffleModeEnabled(): Boolean = shuffleModeEnabled && queue.size > 1

    private fun applyQueuePlaybackMode(player: ExoPlayer) {
        player.repeatMode = currentRepeatMode()
        val shouldShuffle = currentShuffleModeEnabled()
        if (shouldShuffle && queue.first().playOnceBeforeQueue) {
            // The removed item must play before the shuffled queue, then disappear from it.
            val order = listOf(0) + (1 until queue.size).shuffled()
            player.setShuffleOrder(ShuffleOrder.DefaultShuffleOrder(order.toIntArray(), Random.nextLong()))
        }
        player.shuffleModeEnabled = shouldShuffle
    }

    private fun currentQueueIndexFor(descriptors: List<NativeMediaItemDescriptor>): Int {
        return if (descriptors.isEmpty()) 0 else currentQueueIndex.coerceIn(0, descriptors.lastIndex)
    }

    fun release() {
        _player?.release()
        _player = null
        audioEffects.release()
        lastSyncedAudioSessionId = C.AUDIO_SESSION_ID_UNSET
    }

    private fun audioEffectsSnapshot(): Map<String, Any?> = audioEffects.snapshot()

    private fun eqCapabilitiesSnapshot(): Map<String, Any?> =
        audioEffects.eqCapabilitiesSnapshot()
}

internal fun effectiveNativePlaybackVolume(
    playerVolume: Float,
    fadeMultiplier: Float,
    focusDuckMultiplier: Float
): Float = playerVolume.coerceAtLeast(0f) *
    fadeMultiplier.coerceIn(0f, 1f) *
    focusDuckMultiplier.coerceIn(0f, 1f)

internal interface NativePlaybackSessionSnapshotSource {
    fun currentAudioSessionId(): Int
    fun syncAudioSessionState(audioSessionId: Int)
    fun snapshot(): Map<String, Any?>
    fun shouldPublishSnapshot(
        snapshot: Map<String, Any?>,
        includePositionChange: Boolean = false
    ): Boolean = true
}

internal fun snapshotsEquivalentIgnoringProgress(
    previous: Map<String, Any?>,
    current: Map<String, Any?>
): Boolean {
    for ((key, value) in current) {
        if (key == "positionMs" || key == "bufferedPositionMs") continue
        if (!previous.containsKey(key) || previous[key] != value) return false
    }
    for (key in previous.keys) {
        if (key == "positionMs" || key == "bufferedPositionMs") continue
        if (!current.containsKey(key)) return false
    }
    return true
}

internal fun publishNativePlaybackSessionState(
    session: NativePlaybackSessionSnapshotSource,
    listeners: Collection<(Map<String, Any?>) -> Unit>,
    includePositionChange: Boolean = false
): Map<String, Any?> {
    val audioSessionId = session.currentAudioSessionId()
    if (audioSessionId != C.AUDIO_SESSION_ID_UNSET) {
        session.syncAudioSessionState(audioSessionId)
    }
    val snapshot = session.snapshot()
    if (!session.shouldPublishSnapshot(snapshot, includePositionChange)) return snapshot
    for (listener in listeners) {
        try {
            listener(snapshot)
        } catch (_: Exception) {
            // Prevent one broken listener from crashing the service.
        }
    }
    return snapshot
}

private fun normalizeSpeed(speed: Float): Float = speed.coerceIn(
    NATIVE_PLAYBACK_SPEED_MIN.toFloat(),
    NATIVE_PLAYBACK_SPEED_MAX.toFloat()
)

internal fun shouldCreatePlayerForConfiguration(
    deferPlayerCreation: Boolean,
    hasPlayer: Boolean
): Boolean = !deferPlayerCreation || hasPlayer

internal fun noiseReductionGainFor(frequencyHz: Int): Float {
    return when {
        frequencyHz <= NOISE_REDUCTION_LOW_RUMBLE_CUTOFF_HZ -> NOISE_REDUCTION_LOW_GAIN_DB
        frequencyHz >= NOISE_REDUCTION_HIGH_HISS_CUTOFF_HZ -> NOISE_REDUCTION_HIGH_GAIN_DB
        else -> 0f
    }
}

internal fun ExoPlayer.playbackStateName(): String {
    return playbackStateName(playbackState)
}

internal fun playbackStateName(playbackState: Int): String {
    return when (playbackState) {
        Player.STATE_IDLE -> "idle"
        Player.STATE_BUFFERING -> "buffering"
        Player.STATE_READY -> "ready"
        Player.STATE_ENDED -> "completed"
        else -> "unknown"
    }
}

internal fun durationOrNull(duration: Long): Long? {
    return if (duration == C.TIME_UNSET || duration < 0L) null else duration
}
