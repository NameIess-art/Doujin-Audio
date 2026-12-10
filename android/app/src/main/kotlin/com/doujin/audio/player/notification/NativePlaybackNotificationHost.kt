@file:androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])

package com.doujin.audio.player.notification

import android.app.Service
import android.content.Intent
import android.graphics.Bitmap
import androidx.media3.session.MediaSession
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_DISMISS
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_NEXT
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_PLAY
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_PAUSE
import com.doujin.audio.player.service.NativePlaybackForegroundHost
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_PREVIOUS
import com.doujin.audio.player.session.NativeMediaSessionHost
import com.doujin.audio.player.session.NativePlaybackSession

internal class NativePlaybackNotificationHost(
    service: Service,
    transportIntent: (String, String) -> Intent,
    onArtworkLoaded: (String) -> Unit,
    private val mediaSessionHost: () -> NativeMediaSessionHost,
    private val foregroundSession: () -> NativePlaybackSession?,
    private val isPlaybackIntended: (String) -> Boolean,
    private val isForegroundStarted: () -> Boolean,
    private val isPlayingOrRecovering: () -> Boolean,
    private val shouldKeepAlive: () -> Boolean,
    private val isSuspended: () -> Boolean,
    private val hasUiListeners: () -> Boolean,
    private val lookupSession: (String) -> NativePlaybackSession?,
    private val play: (String) -> Unit,
    private val pause: (String) -> Unit,
    private val seek: (String, Long) -> NativePlaybackSession?,
    private val skip: (NativePlaybackSession, Boolean) -> Unit,
    private val onDismiss: () -> Unit,
    private val onIdle: () -> Unit,
    private val onActive: () -> Unit,
    private val syncWakeLocks: () -> Unit,
    private val info: (String, NativePlaybackSession?) -> Unit,
    private val warn: (String, NativePlaybackSession?, Throwable) -> Unit
) : NativePlaybackForegroundHost {
    private val notification = NativeForegroundPlaybackNotification(service, transportIntent)
    val artworkLoader = NativeNotificationArtworkLoader(service.applicationContext, onArtworkLoaded)
    var pausedSession: PausedNotificationSession? = null

    fun ensureChannel() = notification.ensureChannel()

    private fun artworkFor(uri: String?): Bitmap? =
        artworkLoader.peekCached(uri) ?: run {
            artworkLoader.requestIfNeeded(uri)
            null
        }

    override val hasPlaybackToKeepAlive: Boolean get() = shouldKeepAlive()
    override val playbackSuspended: Boolean get() = isSuspended()
    override val hasActiveUiListeners: Boolean get() = hasUiListeners()
    override val hasPausedNotification: Boolean get() = pausedSession != null

    override fun onIdleStop() = onIdle()
    override fun onActiveSync() = onActive()
    override fun onSyncStateChanged() = syncWakeLocks()

    override fun isForegroundNotificationPosted(): Boolean? =
        if (isPlayingOrRecovering()) notification.isPosted() else null

    override fun logInfo(message: String) = info(message, foregroundSession())

    override fun logWarn(message: String, error: Throwable) = warn(message, foregroundSession(), error)

    override fun playbackSignature(): String? {
        if (!isForegroundStarted() && !isPlayingOrRecovering()) return null
        val session = foregroundSession() ?: return null
        val artwork = artworkFor(session.artUri)
        val host = mediaSessionHost()
        return notification.signature(
            session = session,
            mediaSession = host.current(),
            attachedToPlayer = host.isAttachedTo(session.playerOrNull()),
            playbackIntended = isPlaybackIntended(session.sessionId),
            hasArtwork = artwork != null
        )
    }

    override fun pausedNotificationSignature(): String? {
        val paused = pausedSession ?: return null
        val artwork = artworkFor(paused.artUri)
        return notification.pausedSignature(
            paused = paused,
            mediaSession = mediaSessionHost().current(),
            hasArtwork = artwork != null
        )
    }

    override fun startPlaybackForeground() = showPlayback(initial = true)
    override fun updatePlaybackForeground() = showPlayback(initial = false)

    private fun showPlayback(initial: Boolean) {
        val session = foregroundSession()
        val artwork = artworkFor(session?.artUri)
        val mediaSession = mediaSessionHost().ensure()
        val intended = session?.let { isPlaybackIntended(it.sessionId) } == true
        if (initial) {
            notification.startPlayback(session, mediaSession, intended, artwork)
        } else {
            notification.updatePlayback(session, mediaSession, intended, artwork)
        }
    }

    override fun startBootstrapForeground() {
        val host = mediaSessionHost()
        host.ensureBootstrap()
        notification.startBootstrap(host.current())
    }

    override fun stopForeground(wasStarted: Boolean) = notification.stop(wasStarted)

    override fun demoteToPausedNotification(wasStarted: Boolean) {
        if (pausedSession == null) stopForeground(wasStarted) else showPaused(wasStarted)
    }

    override fun updatePausedNotification() = showPaused(wasForeground = false)

    private fun showPaused(wasForeground: Boolean) {
        val paused = pausedSession ?: return
        val artwork = artworkFor(paused.artUri)
        notification.showPaused(paused, attachPaused(paused), wasForeground, artwork)
    }

    fun handleTransport(command: String, sessionId: String) {
        val isPausedTarget = pausedSession?.sessionId == sessionId
        if (command == NATIVE_PLAYBACK_TRANSPORT_DISMISS) {
            if (isPausedTarget) {
                pausedSession = null
                onDismiss()
            }
            return
        }
        val target = lookupSession(sessionId) ?: return
        if (!isPausedTarget && foregroundSession() !== target) return
        when (command) {
            NATIVE_PLAYBACK_TRANSPORT_PREVIOUS -> skip(target, false)
            NATIVE_PLAYBACK_TRANSPORT_NEXT -> skip(target, true)
            NATIVE_PLAYBACK_TRANSPORT_PLAY -> play(sessionId)
            NATIVE_PLAYBACK_TRANSPORT_PAUSE -> pause(sessionId)
        }
    }

    fun attachPaused(paused: PausedNotificationSession): MediaSession? =
        mediaSessionHost().attachPaused(
            snapshot = paused,
            onResume = { handleTransport(NATIVE_PLAYBACK_TRANSPORT_PLAY, paused.sessionId) },
            onPrevious = { handleTransport(NATIVE_PLAYBACK_TRANSPORT_PREVIOUS, paused.sessionId) },
            onNext = { handleTransport(NATIVE_PLAYBACK_TRANSPORT_NEXT, paused.sessionId) },
            onSeek = { positionMs ->
                if (pausedSession?.sessionId == paused.sessionId) {
                    seek(paused.sessionId, positionMs)?.let(::updatePausedSession)
                }
            },
            onStop = { handleTransport(NATIVE_PLAYBACK_TRANSPORT_DISMISS, paused.sessionId) }
        )

    fun updatePausedSession(session: NativePlaybackSession) {
        val updated = session.pausedNotificationSnapshot()
        pausedSession = updated
        mediaSessionHost().updatePausedSnapshot(updated)
    }

    fun updatePausedArtwork(sessionId: String, path: String, artwork: String?): Boolean {
        val paused = pausedSession ?: return false
        if (paused.sessionId != sessionId || paused.path != path || paused.artUri == artwork) {
            return false
        }
        val updated = paused.copy(artUri = artwork)
        pausedSession = updated
        mediaSessionHost().updatePausedSnapshot(updated)
        if (artwork != null) artworkLoader.requestIfNeeded(artwork)
        return true
    }
}
