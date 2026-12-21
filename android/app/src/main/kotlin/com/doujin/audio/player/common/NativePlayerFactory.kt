@file:androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])

package com.doujin.audio.player.common

import com.doujin.audio.player.effects.StereoSpatialRenderer
import com.doujin.audio.player.effects.StereoSpatialResponses
import com.doujin.audio.player.session.*

import android.content.Context
import android.net.Uri
import android.os.Looper
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.exoplayer.audio.DefaultAudioSink
import androidx.media3.exoplayer.audio.SilenceSkippingAudioProcessor
import androidx.media3.common.audio.SonicAudioProcessor
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.TransferListener
import androidx.media3.datasource.cache.CacheDataSink
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.database.StandaloneDatabaseProvider
import com.doujin.audio.common.network.NetworkRouteRuntime
import androidx.media3.datasource.ResolvingDataSource
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.source.MediaSource
import java.io.File
import java.util.concurrent.Executors

/**
 * Wake mode for a specific playback URI.
 *
 * [C.WAKE_MODE_NETWORK] additionally makes ExoPlayer hold a Wi-Fi lock, which
 * disables Wi-Fi power save. That is required for streamed items but pure
 * overhead for local files, so only network schemes opt into it.
 */
internal fun isNativePlaybackNetworkUri(uri: String?): Boolean {
    val scheme = uri
        ?.substringBefore("://", missingDelimiterValue = "")
        ?.trim()
        ?.lowercase()
        .orEmpty()
    return scheme == "http" || scheme == "https" || scheme == "rtsp" || scheme == "rtmp"
}

/**
 * Decided over the whole queue rather than the current item so the mode stays
 * stable across media-item transitions and a Wi-Fi lock is already held while
 * ExoPlayer prefetches an upcoming network item.
 */
internal fun nativePlaybackWakeModeForUris(uris: Iterable<String?>): Int {
    return if (uris.any(::isNativePlaybackNetworkUri)) {
        C.WAKE_MODE_NETWORK
    } else {
        C.WAKE_MODE_LOCAL
    }
}

/**
 * Keep the player's channel layout untouched by Android's optional spatializer.
 *
 * The library is responsible for the explicit audio effects below. Letting the
 * platform spatializer pick a layout can turn a separated stereo source into a
 * device-dependent center/mono image on some Android audio routes.
 */
internal fun nativePlaybackAudioAttributes(): androidx.media3.common.AudioAttributes =
    androidx.media3.common.AudioAttributes.Builder()
        .setUsage(C.USAGE_MEDIA)
        .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
        .setSpatializationBehavior(C.SPATIALIZATION_BEHAVIOR_NEVER)
        .build()

/**
 * Network audio keeps its forward buffer through Doze/network throttling.
 * Local audio keeps 15s of forward buffer to absorb screen-off I/O and CPU
 * jitter while local video stays capped by the byte target.
 */
internal fun nativePlaybackLoadControl(): DefaultLoadControl =
    DefaultLoadControl.Builder()
        .setBufferDurationsMsForStreaming(
            /* minBufferMs = */ 60_000,
            /* maxBufferMs = */ 120_000,
            /* bufferForPlaybackMs = */ 2_500,
            /* bufferForPlaybackAfterRebufferMs = */ 5_000
        )
        .setBufferDurationsMsForLocalPlayback(
            /* minBufferMs = */ 15_000,
            DefaultLoadControl.DEFAULT_MAX_BUFFER_FOR_LOCAL_PLAYBACK_MS,
            DefaultLoadControl.DEFAULT_BUFFER_FOR_PLAYBACK_FOR_LOCAL_PLAYBACK_MS,
            DefaultLoadControl.DEFAULT_BUFFER_FOR_PLAYBACK_AFTER_REBUFFER_FOR_LOCAL_PLAYBACK_MS
        )
        .setPrioritizeTimeOverSizeThresholdsForStreaming(true)
        .setPrioritizeTimeOverSizeThresholdsForLocalPlayback(false)
        .setBackBuffer(0, false)
        .build()

private const val ASMR_ACCEPT_LANGUAGE = "zh-CN,zh;q=0.9,en;q=0.8"

internal fun nativePlaybackRequestHeadersForHost(host: String?): Map<String, String> {
    val normalized = host?.trim()?.lowercase().orEmpty()
    if (normalized == "japaneseasmr.com" || normalized.endsWith(".japaneseasmr.com") ||
        normalized == "v.weeab0o.xyz" || normalized == "pic.weeabo0.xyz") {
        return mapOf("Referer" to "https://japaneseasmr.com/")
    }
    val isAsmrMediaHost = normalized == "asmr.one" ||
        normalized.endsWith(".asmr.one") ||
        normalized == "asmr-100.com" ||
        normalized.endsWith(".asmr-100.com") ||
        normalized == "asmr-200.com" ||
        normalized.endsWith(".asmr-200.com") ||
        normalized == "asmr-300.com" ||
        normalized.endsWith(".asmr-300.com") ||
        normalized == "kiko-play-niptan.one" ||
        normalized.endsWith(".kiko-play-niptan.one")
    if (!isAsmrMediaHost) return emptyMap()
    return mapOf(
        "Accept-Language" to ASMR_ACCEPT_LANGUAGE
    )
}

internal fun nativePlaybackMediaDataSourceFactory(
    delegate: DataSource.Factory,
    mediaItem: MediaItem
): DataSource.Factory {
    val headers = (mediaItem.localConfiguration?.tag as? NativeMediaItemDescriptor)?.httpHeaders.orEmpty()
    if (headers.isEmpty()) return delegate
    // Scope the factory to the item so HLS playlists, keys and segments inherit
    // its headers even when the player preloads another queue item concurrently.
    return ResolvingDataSource.Factory(delegate) { it.withAdditionalHeaders(headers) }
}

internal val NATIVE_PLAYER_RELEVANT_EVENTS = intArrayOf(
    Player.EVENT_PLAYBACK_STATE_CHANGED,
    Player.EVENT_PLAY_WHEN_READY_CHANGED,
    Player.EVENT_IS_PLAYING_CHANGED,
    Player.EVENT_MEDIA_ITEM_TRANSITION,
    Player.EVENT_POSITION_DISCONTINUITY,
    Player.EVENT_PLAYBACK_PARAMETERS_CHANGED,
    Player.EVENT_REPEAT_MODE_CHANGED,
    Player.EVENT_SHUFFLE_MODE_ENABLED_CHANGED,
    Player.EVENT_PLAYER_ERROR,
    Player.EVENT_TIMELINE_CHANGED,
    Player.EVENT_VIDEO_SIZE_CHANGED,
    Player.EVENT_AUDIO_SESSION_ID
)

internal fun isRelevantPlayerEvents(events: Player.Events): Boolean =
    events.containsAny(*NATIVE_PLAYER_RELEVANT_EVENTS)

internal interface NativePlayerEventCallbacks {
    fun onPlaybackStateChanged(sessionId: String, playbackState: Int)
    fun onMediaItemTransition(sessionId: String, reason: Int)
    fun onPlayerEvents(sessionId: String, positionChanged: Boolean = false)
    fun onPlayWhenReadyChanged(sessionId: String, playWhenReady: Boolean, reason: Int)
    fun onIsPlayingChanged(sessionId: String, isPlaying: Boolean)
    fun onPlayerError(sessionId: String, error: PlaybackException)
}

internal class NativePlayerFactory(
    private val context: Context,
    private val resolveUriToPath: (String) -> String? = { null },
    private val isCurrentPlayer: (String, Player) -> Boolean,
    private val callbacks: NativePlayerEventCallbacks
) {
    val spatialResponses: StereoSpatialResponses by lazy {
        StereoSpatialResponses.load(context.assets).also { responses ->
            Thread({
                try {
                    StereoSpatialRenderer.prewarmSampleRates(responses)
                } catch (_: Throwable) {
                    // Best-effort off-audio-thread kernel prewarm.
                }
            }, "doujin-spatial-prewarm").apply { isDaemon = true }.start()
        }
    }

    fun create(
        sessionId: String,
        audioProcessors: Array<AudioProcessor>
    ): ExoPlayer {
        val chain = DefaultAudioSink.DefaultAudioProcessorChain(
            audioProcessors,
            SilenceSkippingAudioProcessor(
                STRICT_SKIP_SILENCE_MIN_DURATION_US,
                20_000L,
                STRICT_SKIP_SILENCE_THRESHOLD_LEVEL
            ),
            SonicAudioProcessor()
        )
        val renderersFactory = object : DefaultRenderersFactory(context) {
            override fun buildAudioSink(
                context: Context,
                enableFloatOutput: Boolean,
                enableAudioTrackPlaybackParams: Boolean
            ) = DefaultAudioSink.Builder(context)
                .setAudioProcessorChain(chain)
                .setEnableFloatOutput(enableFloatOutput)
                .setEnableAudioTrackPlaybackParams(enableAudioTrackPlaybackParams)
                .build()
        }.apply {
            setEnableDecoderFallback(true)
        }
        val httpDataSourceFactory = OkHttpDataSource.Factory(NetworkRouteRuntime.get(context))
        val cachedHttpFactory: DataSource.Factory = NativePlaybackMediaCache.wrapHttpFactory(
            context,
            httpDataSourceFactory,
        )
        val defaultDataSourceFactory = DefaultDataSource.Factory(context, cachedHttpFactory)
        val resolvingDataSourceFactory = ResolvingDataSource.Factory(defaultDataSourceFactory) { dataSpec ->
            // ResolvingDataSource runs on the loader thread, never on the player's
            // application Looper. SAF filesystem checks belong here.
            val resolved = if (dataSpec.uri.scheme == "content") {
                resolveUriToPath(dataSpec.uri.toString())?.let { path ->
                    java.io.File(path).takeIf { it.exists() && it.canRead() }
                }?.let { dataSpec.withUri(Uri.fromFile(it)) } ?: dataSpec
            } else dataSpec
            val headers = nativePlaybackRequestHeadersForHost(resolved.uri.host)
            if (headers.isEmpty()) resolved else resolved.withAdditionalHeaders(headers + resolved.httpRequestHeaders)
        }
        val defaultMediaSourceFactory = DefaultMediaSourceFactory(resolvingDataSourceFactory)
        val mediaSourceFactory = object : MediaSource.Factory by defaultMediaSourceFactory {
            override fun createMediaSource(mediaItem: MediaItem): MediaSource {
                val dataSources = nativePlaybackMediaDataSourceFactory(resolvingDataSourceFactory, mediaItem)
                return if (dataSources === resolvingDataSourceFactory) {
                    defaultMediaSourceFactory.createMediaSource(mediaItem)
                } else DefaultMediaSourceFactory(dataSources).createMediaSource(mediaItem)
            }
        }

        return ExoPlayer.Builder(context, renderersFactory)
            .setMediaSourceFactory(mediaSourceFactory)
            .setLoadControl(nativePlaybackLoadControl())
            // The session applies the URI-specific mode before prepare().
            .setWakeMode(C.WAKE_MODE_LOCAL)
            .setHandleAudioBecomingNoisy(false)
            .build()
            .also { player ->
                player.setAudioAttributes(
                    nativePlaybackAudioAttributes(),
                    /* handleAudioFocus = */ false,
                )
                player.addListener(object : Player.Listener {
                    override fun onPlaybackStateChanged(playbackState: Int) {
                        if (!isCurrentPlayer(sessionId, player) || player.playbackState != playbackState) return
                        callbacks.onPlaybackStateChanged(sessionId, playbackState)
                    }

                    override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
                        if (!isCurrentPlayer(sessionId, player)) return
                        callbacks.onMediaItemTransition(sessionId, reason)
                    }

                    override fun onEvents(player: Player, events: Player.Events) {
                        if (!isCurrentPlayer(sessionId, player)) return
                        if (!isRelevantPlayerEvents(events)) return
                        callbacks.onPlayerEvents(
                            sessionId = sessionId,
                            positionChanged = events.contains(Player.EVENT_POSITION_DISCONTINUITY)
                        )
                    }

                    override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                        if (!isCurrentPlayer(sessionId, player) || player.playWhenReady != playWhenReady) return
                        callbacks.onPlayWhenReadyChanged(sessionId, playWhenReady, reason)
                    }

                    override fun onIsPlayingChanged(isPlaying: Boolean) {
                        if (!isCurrentPlayer(sessionId, player)) return
                        callbacks.onIsPlayingChanged(sessionId, isPlaying)
                    }

                    override fun onPlayerError(error: PlaybackException) {
                        if (!isCurrentPlayer(sessionId, player)) return
                        callbacks.onPlayerError(sessionId, error)
                    }
                })
            }
    }
}

/**
 * Process-wide Media3 [SimpleCache] shared across all ExoPlayer sessions for
 * HTTP/HTTPS streams (including HLS segments), avoiding duplicate parallel
 * downloads and enabling instant replay/seek from local disk.
 */
internal object NativePlaybackMediaCache {
    private const val CACHE_DIR_NAME = "exoplayer_media_cache"
    private const val MAX_CACHE_BYTES = 150L * 1024L * 1024L
    private const val FRAGMENT_SIZE_BYTES = 2L * 1024L * 1024L

    private val lock = Any()
    private val initExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "doujin-media-cache-init").apply { isDaemon = true }
    }

    @Volatile
    private var cache: SimpleCache? = null

    @Volatile
    private var prewarmScheduled = false

    fun prewarmAsync(context: Context) {
        if (cache != null || prewarmScheduled) return
        val appContext = context.applicationContext ?: context
        synchronized(lock) {
            if (cache != null || prewarmScheduled) return
            prewarmScheduled = true
        }
        initExecutor.execute {
            getOrCreate(appContext)
        }
    }

    fun wrapHttpFactory(
        context: Context,
        upstream: DataSource.Factory
    ): DataSource.Factory {
        val appContext = context.applicationContext ?: context
        // Defer SimpleCache creation until an HTTP stream actually opens on
        // ExoPlayer's background loader thread so NativePlayerFactory.create()
        // performs zero disk/SQLite I/O on the main Looper and local file
        // playback never touches SimpleCache at all.
        return DataSource.Factory {
            LazyCachedHttpDataSource(
                upstream = upstream,
                resolveCache = {
                    if (Looper.myLooper() == Looper.getMainLooper()) {
                        prewarmAsync(appContext)
                        cache
                    } else {
                        getOrCreate(appContext)
                    }
                }
            )
        }
    }

    internal fun peekCacheForTest(): SimpleCache? = cache

    private fun getOrCreate(context: Context): SimpleCache? {
        cache?.let { return it }
        return synchronized(lock) {
            cache?.let { return it }
            runCatching {
                val appContext = context.applicationContext ?: context
                val dir = File(appContext.cacheDir, CACHE_DIR_NAME).apply { mkdirs() }
                SimpleCache(
                    dir,
                    LeastRecentlyUsedCacheEvictor(MAX_CACHE_BYTES),
                    StandaloneDatabaseProvider(appContext),
                ).also { cache = it }
            }.getOrNull()
        }
    }

    private class LazyCachedHttpDataSource(
        private val upstream: DataSource.Factory,
        private val resolveCache: () -> SimpleCache?
    ) : DataSource {
        private val transferListeners = mutableListOf<TransferListener>()
        private var delegate: DataSource? = null
        private var usingCache = false

        override fun addTransferListener(transferListener: TransferListener) {
            transferListeners += transferListener
            delegate?.addTransferListener(transferListener)
        }

        override fun open(dataSpec: DataSpec): Long {
            val active = ensureDelegate()
            return active.open(dataSpec)
        }

        override fun read(buffer: ByteArray, offset: Int, length: Int): Int =
            delegate?.read(buffer, offset, length) ?: C.RESULT_END_OF_INPUT

        override fun getUri(): Uri? = delegate?.uri

        override fun getResponseHeaders(): Map<String, List<String>> =
            delegate?.responseHeaders ?: emptyMap()

        override fun close() {
            delegate?.close()
        }

        private fun ensureDelegate(): DataSource {
            val existing = delegate
            if (existing != null && usingCache) return existing
            val activeCache = resolveCache()
            if (existing != null && activeCache == null) return existing
            val next = if (activeCache != null) {
                usingCache = true
                CacheDataSource.Factory()
                    .setCache(activeCache)
                    .setUpstreamDataSourceFactory(upstream)
                    .setCacheWriteDataSinkFactory(
                        CacheDataSink.Factory()
                            .setCache(activeCache)
                            .setFragmentSize(FRAGMENT_SIZE_BYTES)
                    )
                    .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
                    .createDataSource()
            } else {
                upstream.createDataSource()
            }
            transferListeners.forEach(next::addTransferListener)
            delegate = next
            return next
        }
    }
}
