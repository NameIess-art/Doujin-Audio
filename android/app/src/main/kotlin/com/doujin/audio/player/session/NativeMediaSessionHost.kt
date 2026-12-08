@file:androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])

package com.doujin.audio.player.session

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Looper
import androidx.media3.common.C
import androidx.media3.common.FlagSet
import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.SimpleBasePlayer
import androidx.media3.common.util.BitmapLoader
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.MediaSession
import com.doujin.audio.MainActivity
import com.doujin.audio.player.notification.PausedNotificationSession
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import java.util.concurrent.CopyOnWriteArraySet

internal class NativeMediaSessionHost(
    private val context: Context,
    private val candidate: () -> NativePlaybackSession?,
    onPlayerCommand: (Int) -> Unit,
    private val onSetPlayWhenReady: (NativePlaybackSession, Boolean) -> Boolean,
    private val onPaused: (NativePlaybackSession) -> Unit,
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
        snapshot: PausedNotificationSession,
        onResume: () -> Unit,
        onPrevious: () -> Unit,
        onNext: () -> Unit,
        onSeek: (Long) -> Unit,
        onStop: () -> Unit
    ): MediaSession? {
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

    fun updatePausedSnapshot(snapshot: PausedNotificationSession) {
        val pausedPlayer = resources.currentSession?.player as? PausedMediaSessionPlayer ?: return
        if (pausedPlayer.sessionId == snapshot.sessionId) {
            pausedPlayer.updateSnapshot(snapshot)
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
        sessionActivityPendingIntent()?.let(builder::setSessionActivity)
        return builder.build()
    }

    private fun sessionActivityPendingIntent(): PendingIntent? {
        val launchIntent = Intent(context, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        if (context.packageManager.resolveActivity(launchIntent, 0) == null) return null
        return PendingIntent.getActivity(
            context,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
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
        resources.onPlayerAttached(Player::release)
    }

    private fun sessionPlayer(player: ExoPlayer, session: NativePlaybackSession): MediaSessionPlayer =
        MediaSessionPlayer(
            delegate = player,
            onSetPlayWhenReady = { onSetPlayWhenReady(session, it) },
            onPaused = { onPaused(session) },
            hasArtworkOverride = session::hasArtworkOverrideFor,
            artworkOverrideFor = session::artworkOverrideFor
        )
}

// Media3 uses one command code for play and pause. Intercept the actual request
// on the session player so native playback commands still use ExoPlayer directly.
internal class MediaSessionPlayer(
    val delegate: Player,
    private val onSetPlayWhenReady: (Boolean) -> Boolean,
    private val onPaused: () -> Unit = {},
    private val hasArtworkOverride: (String?) -> Boolean = { false },
    private val artworkOverrideFor: (String?) -> String? = { null }
) : ForwardingPlayer(delegate) {
    private val listeners = CopyOnWriteArraySet<Player.Listener>()

    override fun addListener(listener: Player.Listener) {
        listeners.add(listener)
        super.addListener(listener)
    }

    override fun removeListener(listener: Player.Listener) {
        listeners.remove(listener)
        super.removeListener(listener)
    }

    override fun getMediaMetadata(): MediaMetadata {
        val base = super.getMediaMetadata()
        val mediaId = delegate.currentMediaItem?.mediaId
        if (!hasArtworkOverride(mediaId)) return base
        val overrideUri = artworkOverrideFor(mediaId)?.let(Uri::parse)
        if (base.artworkUri == overrideUri) return base
        return base.buildUpon().setArtworkUri(overrideUri).build()
    }

    override fun getCurrentMediaItem(): MediaItem? {
        val item = super.getCurrentMediaItem() ?: return null
        if (!hasArtworkOverride(item.mediaId)) return item
        val overrideUri = artworkOverrideFor(item.mediaId)?.let(Uri::parse)
        if (item.mediaMetadata.artworkUri == overrideUri) return item
        val metadata = item.mediaMetadata.buildUpon().setArtworkUri(overrideUri).build()
        return item.buildUpon().setMediaMetadata(metadata).build()
    }

    fun notifyMediaMetadataChanged() {
        val updated = mediaMetadata
        val events = Player.Events(
            FlagSet.Builder().add(Player.EVENT_MEDIA_METADATA_CHANGED).build()
        )
        listeners.forEach { listener ->
            listener.onMediaMetadataChanged(updated)
            listener.onEvents(this, events)
        }
    }

    override fun play() = setPlayWhenReady(true)

    override fun pause() = setPlayWhenReady(false)

    override fun setPlayWhenReady(playWhenReady: Boolean) {
        val wasPlaying = delegate.playWhenReady
        if (!onSetPlayWhenReady(playWhenReady)) return
        super.setPlayWhenReady(playWhenReady)
        if (wasPlaying && !playWhenReady && !delegate.playWhenReady) onPaused()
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
            positionMs != C.TIME_UNSET -> {
                val targetMs = positionMs.coerceAtLeast(0L)
                snapshot = snapshot.copy(positionMs = targetMs)
                onSeek(targetMs)
            }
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
