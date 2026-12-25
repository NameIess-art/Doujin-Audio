@file:androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])

package com.doujin.audio.player.session

import android.content.Context
import android.net.Uri
import android.os.Looper
import androidx.media3.common.C
import androidx.media3.common.FlagSet
import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.SimpleBasePlayer
import androidx.media3.common.Timeline
import androidx.media3.exoplayer.source.ForwardingTimeline
import androidx.media3.common.util.BitmapLoader
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.MediaSession
import com.doujin.audio.player.notification.PlaybackDetailIntent
import com.doujin.audio.player.notification.PausedNotificationSession
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import java.util.concurrent.ConcurrentHashMap

internal class NativeMediaSessionHost(
    private val context: Context,
    private val privatePlayback: () -> Boolean,
    private val candidate: () -> NativePlaybackSession?,
    private val subtitleFor: (String, String?) -> String?,
    onPlayerCommand: (Int) -> Unit,
    private val onSetPlayWhenReady: (NativePlaybackSession, Boolean) -> Unit,
    private val onSessionCreated: (MediaSession) -> Unit = {},
    private val onSessionReleased: (MediaSession) -> Unit = {},
    private val bitmapLoader: BitmapLoader? = null,
    logSecurityEvent: (String, Throwable?) -> Unit,
    private val logInfo: (String, NativePlaybackSession?) -> Unit,
    private val logWarn: (String, Throwable) -> Unit
) {
    private val callback = NativeMediaSessionCallback(
        appPackageName = context.packageName,
        appUid = context.applicationInfo.uid,
        onPlayerCommand = onPlayerCommand,
        logSecurityEvent = logSecurityEvent
    )
    private val resources = NativeMediaSessionResourceLease<MediaSession, Player>()

    fun current(): MediaSession? = resources.currentSession

    fun isAttachedTo(player: ExoPlayer?): Boolean =
        player != null && (resources.currentSession?.player as? MediaSessionPlayer)?.delegate === player

    fun isAttachedToPausedSession(sessionId: String? = null): Boolean {
        val pausedPlayer = resources.currentSession?.player as? PausedMediaSessionPlayer ?: return false
        return sessionId == null || pausedPlayer.sessionId == sessionId
    }

    fun ensureBootstrap() {
        if (resources.currentSession != null) return
        try {
            resources.installBootstrap(
                createPlayer = { BootstrapPlaceholderPlayer(Looper.getMainLooper()) },
                createSession = ::buildMediaSession,
                releasePlayer = Player::release
            )
            resources.currentSession?.let(onSessionCreated)
        } catch (error: Exception) {
            logWarn("ensure_media_session_for_bootstrap_failed", error)
        }
    }

    fun ensure(): MediaSession? {
        val playbackSession = candidate()
        val player = playbackSession?.playerOrNull() ?: return resources.currentSession
        resources.currentSession?.let { existing ->
            attachPlayer(existing, player, playbackSession)
            return existing
        }
        return resources.installSession {
            buildMediaSession(sessionPlayer(player, playbackSession))
        }.also { session ->
            logInfo("media_session_create", playbackSession)
            onSessionCreated(session)
        }
    }

    fun attachPaused(
        original: PausedNotificationSession,
        onResume: () -> Unit,
        onPrevious: () -> Unit,
        onNext: () -> Unit,
        onSeek: (Long) -> Unit,
        onStop: () -> Unit
    ): MediaSession? {
        val snapshot = displayedSnapshot(original)
        val existing = resources.currentSession
        if (existing != null) {
            val currentPaused = existing.player as? PausedMediaSessionPlayer
            if (currentPaused != null && currentPaused.sessionId == snapshot.sessionId) {
                currentPaused.updateSnapshot(snapshot)
                return existing
            }
            return try {
                resources.replaceBootstrap(
                    createPlayer = {
                        PausedMediaSessionPlayer(
                            looper = Looper.getMainLooper(),
                            initialSnapshot = snapshot,
                            onResume = onResume,
                            onPrevious = onPrevious,
                            onNext = onNext,
                            onSeek = onSeek,
                            onStop = onStop
                        )
                    },
                    attachBootstrap = { session, pausedPlayer ->
                        logInfo("media_session_attach_paused sessionId=${snapshot.sessionId}", null)
                        session.player = pausedPlayer
                        session.setSessionActivity(PlaybackDetailIntent.create(context, snapshot.sessionId))
                    },
                    releasePlayer = Player::release
                )
                existing
            } catch (error: Exception) {
                logWarn("attach_paused_media_session_failed", error)
                existing
            }
        }
        return try {
            resources.installBootstrap(
                createPlayer = {
                    PausedMediaSessionPlayer(
                        looper = Looper.getMainLooper(),
                        initialSnapshot = snapshot,
                        onResume = onResume,
                        onPrevious = onPrevious,
                        onNext = onNext,
                        onSeek = onSeek,
                        onStop = onStop
                    )
                },
                createSession = ::buildMediaSession,
                releasePlayer = Player::release
            ).also { session ->
                logInfo("media_session_create_paused sessionId=${snapshot.sessionId}", null)
                onSessionCreated(session)
            }
        } catch (error: Exception) {
            logWarn("create_paused_media_session_failed", error)
            null
        }
    }

    private fun displayedSnapshot(snapshot: PausedNotificationSession) =
        if (privatePlayback()) snapshot.copy(
            path = null, title = "Doujin Audio", subtitle = null, artUri = null
        ) else snapshot.copy(subtitle = subtitleFor(snapshot.sessionId, snapshot.path))

    fun refreshPrivacy(paused: PausedNotificationSession?) {
        (current()?.player as? MediaSessionPlayer)?.notifyMediaMetadataChanged(privacyChanged = true)
        if (paused != null) updatePausedSnapshot(paused)
    }

    fun updatePausedSnapshot(snapshot: PausedNotificationSession) {
        val pausedPlayer = resources.currentSession?.player as? PausedMediaSessionPlayer ?: return
        if (pausedPlayer.sessionId == snapshot.sessionId) {
            pausedPlayer.updateSnapshot(displayedSnapshot(snapshot))
        }
    }

    fun refreshMetadataForPlayer(player: ExoPlayer?) {
        if (!isAttachedTo(player)) return
        (resources.currentSession?.player as? MediaSessionPlayer)?.notifyMediaMetadataChanged()
    }

    private fun buildMediaSession(player: Player): MediaSession {
        val builder = MediaSession.Builder(context, player)
            .setId("Doujin Audio")
            .setCallback(callback)
        bitmapLoader?.let(builder::setBitmapLoader)
        val id = (player as? PausedMediaSessionPlayer)?.sessionId ?: candidate()?.sessionId
        builder.setSessionActivity(PlaybackDetailIntent.create(context, id))
        return builder.build()
    }

    fun update() {
        val playbackSession = candidate()
        val nextPlayer = playbackSession?.playerOrNull()
        val existing = resources.currentSession
        if (nextPlayer == null) {
            if (!resources.isParkedOnBootstrap) {
                release("no_media_session_candidate")
            }
            return
        }
        if (existing == null) {
            ensure()
            return
        }
        attachPlayer(existing, nextPlayer, playbackSession)
    }

    fun parkIfAttached(player: ExoPlayer?, reason: String) {
        if (!isAttachedTo(player)) return
        try {
            resources.parkToBootstrap(
                createPlayer = { BootstrapPlaceholderPlayer(Looper.getMainLooper()) },
                attachBootstrap = { session, placeholder ->
                    logInfo("media_session_park reason=$reason", null)
                    session.player = placeholder
                },
                releasePlayer = Player::release
            )
        } catch (error: Exception) {
            logWarn("park_media_session_failed reason=$reason", error)
            release(reason)
        }
    }

    fun ensurePlayer(session: NativePlaybackSession): ExoPlayer {
        val player = session.ensurePlayer()
        update()
        ensure()
        return player
    }

    fun release(reason: String) {
        if (!resources.hasResources) return
        logInfo("media_session_release reason=$reason", null)
        resources.currentSession?.let(onSessionReleased)
        resources.release(MediaSession::release, Player::release)
    }

    private fun attachPlayer(
        target: MediaSession,
        player: ExoPlayer,
        session: NativePlaybackSession
    ) {
        if (isAttachedTo(player)) return
        logInfo("media_session_switch_player", session)
        target.player = sessionPlayer(player, session)
        target.setSessionActivity(PlaybackDetailIntent.create(context, session.sessionId))
        resources.onPlayerAttached(Player::release)
    }

    private fun sessionPlayer(player: ExoPlayer, session: NativePlaybackSession): MediaSessionPlayer =
        MediaSessionPlayer(
            delegate = player,
            privatePlayback = privatePlayback,
            onSetPlayWhenReady = { onSetPlayWhenReady(session, it) },
            subtitleFor = { mediaId -> subtitleFor(session.sessionId, mediaId) },
            hasArtworkOverride = session::hasArtworkOverrideFor,
            artworkOverrideFor = session::artworkOverrideFor
        )
}

// Media3 uses one command code for play and pause. Intercept the actual request
// on the session player so native playback commands still use ExoPlayer directly.
internal class MediaSessionPlayer(
    val delegate: Player,
    private val onSetPlayWhenReady: (Boolean) -> Unit,
    private val privatePlayback: () -> Boolean = { false },
    private val subtitleFor: (String?) -> String? = { null },
    private val hasArtworkOverride: (String?) -> Boolean = { false },
    private val artworkOverrideFor: (String?) -> String? = { null }
) : ForwardingPlayer(delegate) {
    private val listeners = ConcurrentHashMap<Player.Listener, Player.Listener>()
    private val hiddenMetadata = MediaMetadata.Builder().setTitle("Doujin Audio").build()

    private fun hiddenItem(index: Int) = MediaItem.Builder()
        .setMediaId("track-$index")
        .setMediaMetadata(hiddenMetadata)
        .build()

    // Media3 also publishes queue windows and transition callbacks to controllers.
    private fun displayedTimeline(source: Timeline): Timeline {
        if (!privatePlayback()) return source
        return object : ForwardingTimeline(source) {
            override fun getWindow(index: Int, window: Timeline.Window, projectionUs: Long): Timeline.Window =
                super.getWindow(index, window, projectionUs).apply { mediaItem = hiddenItem(index) }
        }
    }

    override fun getCurrentTimeline(): Timeline = displayedTimeline(super.getCurrentTimeline())

    override fun getMediaItemAt(index: Int): MediaItem =
        if (privatePlayback()) hiddenItem(index) else super.getMediaItemAt(index)

    override fun getPlaylistMetadata(): MediaMetadata =
        if (privatePlayback()) hiddenMetadata else super.getPlaylistMetadata()

    override fun addListener(listener: Player.Listener) {
        val wrapper = object : Player.Listener by listener {
            override fun onMediaMetadataChanged(metadata: MediaMetadata) =
                listener.onMediaMetadataChanged(displayedMetadata(metadata, delegate.currentMediaItem?.mediaId))

            override fun onPlaylistMetadataChanged(metadata: MediaMetadata) =
                listener.onPlaylistMetadataChanged(if (privatePlayback()) hiddenMetadata else metadata)

            override fun onMediaItemTransition(item: MediaItem?, reason: Int) =
                listener.onMediaItemTransition(item?.let(::displayedItem), reason)

            override fun onTimelineChanged(timeline: Timeline, reason: Int) =
                listener.onTimelineChanged(displayedTimeline(timeline), reason)
        }
        if (listeners.putIfAbsent(listener, wrapper) == null) super.addListener(wrapper)
    }

    override fun removeListener(listener: Player.Listener) {
        listeners.remove(listener)?.let { super.removeListener(it) }
    }

    private fun displayedMetadata(base: MediaMetadata, mediaId: String?): MediaMetadata {
        if (privatePlayback()) return hiddenMetadata
        val cue = subtitleFor(mediaId)
        val itemArtwork = delegate.currentMediaItem
            ?.takeIf { it.mediaId == mediaId }
            ?.mediaMetadata
            ?.artworkUri
        val artwork = if (hasArtworkOverride(mediaId)) {
            artworkOverrideFor(mediaId)?.let(Uri::parse)
        } else {
            base.artworkUri ?: itemArtwork
        }
        // Media3's BitmapLoader prefers artworkData over artworkUri; clear embedded
        // stream artwork whenever an explicit work cover URI is present.
        val clearEmbeddedArtwork = artwork != null && base.artworkData != null
        if (base.artist == cue &&
            base.subtitle == cue &&
            base.artworkUri == artwork &&
            !clearEmbeddedArtwork
        ) {
            return base
        }
        return base.buildUpon()
            .setArtist(cue)
            .setSubtitle(cue)
            .setArtworkUri(artwork)
            .apply {
                if (clearEmbeddedArtwork) {
                    setArtworkData(null, null)
                }
            }
            .build()
    }

    override fun getMediaMetadata(): MediaMetadata =
        displayedMetadata(super.getMediaMetadata(), delegate.currentMediaItem?.mediaId)

    override fun getCurrentMediaItem(): MediaItem? = super.getCurrentMediaItem()?.let(::displayedItem)

    private fun displayedItem(item: MediaItem): MediaItem {
        if (privatePlayback()) return hiddenItem(currentMediaItemIndex)
        val metadata = displayedMetadata(item.mediaMetadata, item.mediaId)
        if (metadata === item.mediaMetadata) return item
        return item.buildUpon().setMediaMetadata(metadata).build()
    }

    fun notifyMediaMetadataChanged(privacyChanged: Boolean = false) {
        val updated = mediaMetadata
        val flags = FlagSet.Builder().add(Player.EVENT_MEDIA_METADATA_CHANGED)
        if (privacyChanged) flags.add(Player.EVENT_TIMELINE_CHANGED).add(Player.EVENT_PLAYLIST_METADATA_CHANGED)
        val events = Player.Events(flags.build())
        listeners.keys.forEach { listener ->
            if (privacyChanged) {
                listener.onTimelineChanged(currentTimeline, Player.TIMELINE_CHANGE_REASON_SOURCE_UPDATE)
                listener.onPlaylistMetadataChanged(playlistMetadata)
            }
            listener.onMediaMetadataChanged(updated)
            listener.onEvents(this, events)
        }
    }

    override fun play() = setPlayWhenReady(true)

    override fun pause() = setPlayWhenReady(false)

    override fun setPlayWhenReady(playWhenReady: Boolean) {
        onSetPlayWhenReady(playWhenReady)
    }
}

internal class PausedMediaSessionPlayer(
    looper: Looper,
    initialSnapshot: PausedNotificationSession,
    private val onResume: () -> Unit,
    private val onPrevious: () -> Unit,
    private val onNext: () -> Unit,
    private val onSeek: (Long) -> Unit,
    private val onStop: () -> Unit
) : SimpleBasePlayer(looper) {
    private var snapshot: PausedNotificationSession = initialSnapshot
    val sessionId: String get() = snapshot.sessionId

    fun updateSnapshot(next: PausedNotificationSession) {
        if (snapshot == next) return
        snapshot = next
        invalidateState()
    }

    override fun getState(): State {
        val current = snapshot
        val commands = Player.Commands.Builder()
            .add(Player.COMMAND_GET_CURRENT_MEDIA_ITEM)
            .add(Player.COMMAND_GET_TIMELINE)
            .add(Player.COMMAND_GET_METADATA)
            .add(Player.COMMAND_PLAY_PAUSE)
            .add(Player.COMMAND_STOP)
        if (current.hasPrevious) {
            commands.add(Player.COMMAND_SEEK_TO_PREVIOUS)
            commands.add(Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM)
        }
        if (current.hasNext) {
            commands.add(Player.COMMAND_SEEK_TO_NEXT)
            commands.add(Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM)
        }
        val durationMs = current.durationMs?.takeIf { it > 0L }
        if (durationMs != null) {
            commands.add(Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM)
            commands.add(Player.COMMAND_SEEK_TO_DEFAULT_POSITION)
        }

        val metadata = MediaMetadata.Builder()
            .setTitle(current.title)
            .setArtist(current.subtitle)
            .setSubtitle(current.subtitle)
            .apply {
                current.artUri?.takeIf(String::isNotBlank)?.let {
                    setArtworkUri(Uri.parse(it))
                }
            }
            .build()
        val currentItem = MediaItem.Builder()
            .setMediaId(current.path ?: current.sessionId)
            .setMediaMetadata(metadata)
            .build()
        val playlist = mutableListOf<MediaItemData>()
        if (current.hasPrevious) {
            playlist += MediaItemData.Builder("paused-prev-${current.sessionId}")
                .setMediaItem(MediaItem.Builder().setMediaId("paused-prev-${current.sessionId}").build())
                .build()
        }
        val currentIndex = playlist.size
        playlist += MediaItemData.Builder(current.path ?: current.sessionId)
            .setMediaItem(currentItem)
            .setMediaMetadata(metadata)
            .setIsSeekable(durationMs != null)
            .apply {
                if (durationMs != null) {
                    setDurationUs(durationMs * 1000L)
                }
            }
            .build()
        if (current.hasNext) {
            playlist += MediaItemData.Builder("paused-next-${current.sessionId}")
                .setMediaItem(MediaItem.Builder().setMediaId("paused-next-${current.sessionId}").build())
                .build()
        }
        val clampedPositionMs = durationMs?.let { current.positionMs.coerceIn(0L, it) }
            ?: current.positionMs.coerceAtLeast(0L)
        return State.Builder()
            .setAvailableCommands(commands.build())
            .setPlayWhenReady(false, Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
            .setPlaybackState(Player.STATE_READY)
            .setPlaylist(playlist)
            .setCurrentMediaItemIndex(currentIndex)
            .setContentPositionMs(clampedPositionMs)
            .setPlaylistMetadata(metadata)
            .build()
    }

    override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> {
        if (playWhenReady) {
            onResume()
        }
        return Futures.immediateVoidFuture()
    }

    override fun handleSeek(
        mediaItemIndex: Int,
        positionMs: Long,
        seekCommand: Int
    ): ListenableFuture<*> {
        val currentIndex = if (snapshot.hasPrevious) 1 else 0
        when {
            seekCommand == Player.COMMAND_SEEK_TO_PREVIOUS ||
                seekCommand == Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM ||
                (mediaItemIndex != C.INDEX_UNSET && mediaItemIndex < currentIndex) -> onPrevious()
            seekCommand == Player.COMMAND_SEEK_TO_NEXT ||
                seekCommand == Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM ||
                (mediaItemIndex != C.INDEX_UNSET && mediaItemIndex > currentIndex) -> onNext()
            seekCommand == Player.COMMAND_SEEK_TO_DEFAULT_POSITION -> onSeek(0L)
            positionMs != C.TIME_UNSET -> onSeek(positionMs.coerceAtLeast(0L))
        }
        return Futures.immediateVoidFuture()
    }

    override fun handleStop(): ListenableFuture<*> {
        onStop()
        return Futures.immediateVoidFuture()
    }
}

internal class BootstrapPlaceholderPlayer(
    looper: Looper
) : SimpleBasePlayer(looper) {
    override fun getState(): State = State.Builder().build()
}
