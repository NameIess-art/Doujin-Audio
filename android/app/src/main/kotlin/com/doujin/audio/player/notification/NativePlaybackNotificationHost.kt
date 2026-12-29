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
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_SEEK_BACKWARD
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_SEEK_FORWARD
import com.doujin.audio.player.session.NativeMediaSessionHost
import com.doujin.audio.player.session.NativePlaybackSession
import com.doujin.audio.player.tile.PlaybackQuickSettingsTileService
import com.doujin.audio.player.widget.PlaybackWidget
import com.doujin.audio.player.widget.PlaybackWidgetController
import com.doujin.audio.player.widget.PlaybackWidgetState
import com.doujin.audio.player.widget.PlaybackWidgetTheme

internal class NativePlaybackNotificationHost(
    service: Service,
    private val privatePlayback: () -> Boolean,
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
    private val publishSubtitleTarget: (String?, String?, Boolean) -> Unit,
    private val hasOtherActiveSession: (String) -> Boolean,
    private val info: (String, NativePlaybackSession?) -> Unit,
    private val warn: (String, NativePlaybackSession?, Throwable) -> Unit
) : NativePlaybackForegroundHost, PlaybackWidgetController {
    private val notification = NativeForegroundPlaybackNotification(service, privatePlayback, ::subtitleFor, transportIntent)
    val artworkLoader = NativeNotificationArtworkLoader(service.applicationContext, onArtworkLoaded)
    var pausedSession: PausedNotificationSession? = null
    private val context = service.applicationContext
    override var widgetState: PlaybackWidgetState? = null
        private set

    override fun syncWidgetForDesktop() {
        if (isForegroundStarted() || pausedSession != null || !PlaybackWidget.hasInstances(context)) return
        val session = foregroundSession()?.takeIf { !it.path.isNullOrBlank() } ?: return
        publishIdleSessionWidget(session)
    }

    override fun syncSubtitleTarget() {
        if (!hasUiListeners()) return
        val target = widgetState?.takeIf { it.path != null }
        publishSubtitleTarget(target?.sessionId, target?.path, target != null && PlaybackWidget.hasInstances(context))
    }

    override fun handleWidgetTransport(command: String, sessionId: String) {
        if (command == NATIVE_PLAYBACK_TRANSPORT_PAUSE) {
            // Player.pause() can synchronously publish idle before a temporary session is retired.
            val session = lookupSession(sessionId) ?: return
            if (foregroundSession() !== session) return
            capturePausedNotificationIfIdle(session, fromWidget = true)
        }
        handleTransport(command, sessionId)
    }

    private fun canShowPaused(session: NativePlaybackSession) =
        !session.isTemporary || PlaybackWidget.hasInstances(context)

    fun pausedCandidate(): PausedNotificationSession? =
        foregroundSession()?.takeIf(::canShowPaused)?.pausedNotificationSnapshot() ?: pausedSession

    fun capturePausedNotificationIfIdle(session: NativePlaybackSession?, fromWidget: Boolean = false) {
        if (session == null || (!fromWidget && !canShowPaused(session))) return
        if (!isForegroundStarted() && pausedSession == null) return
        if (hasOtherActiveSession(session.sessionId)) return
        pausedSession = session.pausedNotificationSnapshot()
    }

    private fun publishWidget(state: PlaybackWidgetState?) {
        val previous = widgetState
        val sameTrack = previous?.sessionId == state?.sessionId && previous?.path == state?.path
        val visible = when {
            privatePlayback() -> state?.copy(
                title = null,
                subtitle = null,
                workSubtitle = null,
                artwork = null,
                path = null
            )
            sameTrack -> state?.copy(subtitle = previous?.subtitle, coverColors = previous?.coverColors)
            else -> state
        }
        if (previous == visible) return
        val controlsOnly = previous != null &&
            visible != null &&
            sameTrack &&
            previous.title == visible.title &&
            previous.subtitle == visible.subtitle &&
            previous.workSubtitle == visible.workSubtitle &&
            previous.artwork === visible.artwork &&
            previous.coverColors == visible.coverColors
        widgetState = visible
        PlaybackWidget.refresh(context, visible, controlsOnly = controlsOnly)
        com.doujin.audio.player.service.NativePlaybackService.notifyQuickSettingsListeners()
        PlaybackQuickSettingsTileService.requestSync(context)
        if (previous?.sessionId != visible?.sessionId || previous?.path != visible?.path) syncSubtitleTarget()
    }

    fun refreshIdleWidget(session: NativePlaybackSession) {
        if (widgetState?.sessionId == session.sessionId) publishIdleSessionWidget(session)
    }

    fun refreshWidgetArtwork(artUri: String) {
        val session = widgetState?.sessionId?.let(lookupSession) ?: return
        if (session.artUri?.trim() == artUri) publishIdleSessionWidget(session)
    }

    private fun publishIdleSessionWidget(session: NativePlaybackSession) {
        val artwork = artworkFor(session.artUri, session)
        publishWidget(
            PlaybackWidgetState(
                sessionId = session.sessionId,
                title = session.title,
                subtitle = null,
                artwork = artwork,
                playing = false,
                previous = session.hasPreviousMediaItem(),
                next = session.hasNextMediaItem(),
                path = session.path,
                workSubtitle = session.subtitle?.trim()?.takeIf(String::isNotEmpty)
            )
        )
    }

    fun updateWidgetCover(sessionId: String, path: String, colors: Map<*, *>?) {
        val state = widgetState ?: return
        if (privatePlayback() || state.sessionId != sessionId || state.path != path) return
        val palette = colors?.let(PlaybackWidgetTheme::palette)
        if (state.coverColors == palette) return
        widgetState = state.copy(coverColors = palette)
        PlaybackWidget.refresh(context, widgetState)
    }

    fun subtitleFor(sessionId: String, path: String?): String? =
        widgetState?.takeIf { !privatePlayback() && it.sessionId == sessionId && it.path == path }?.subtitle

    fun updatePlaybackSubtitle(sessionId: String, path: String, text: String?): Boolean {
        val state = widgetState ?: return false
        if (privatePlayback() || state.sessionId != sessionId || state.path != path) return false
        val line = text?.lineSequence()?.map(String::trim)?.filter(String::isNotEmpty)
            ?.joinToString(" ")?.take(512)?.ifEmpty { null }
        if (state.subtitle == line) return false
        widgetState = state.copy(subtitle = line)
        PlaybackWidget.refresh(context, widgetState, subtitleOnly = true)
        return true
    }

    fun updateActiveSubtitleNotification(isScreenInteractive: Boolean) {
        if (!isScreenInteractive && android.os.Build.FINGERPRINT != "robolectric") return
        val session = foregroundSession() ?: return
        val mediaSession = mediaSessionHost().current()
        val intended = isPlaybackIntended(session.sessionId)
        val artwork = artworkFor(session.artUri, session)
        notification.updatePlayback(session, mediaSession, intended, artwork)
    }

    fun updatePausedSubtitleNotification(isScreenInteractive: Boolean) {
        val paused = pausedSession ?: return
        mediaSessionHost().updatePausedSnapshot(paused)
        if (!isScreenInteractive && android.os.Build.FINGERPRINT != "robolectric") return
        val mediaSession = mediaSessionHost().current()
        val artwork = artworkFor(paused.artUri, lookupSession(paused.sessionId))
        notification.showPaused(paused, mediaSession, wasForeground = false, artwork = artwork)
    }

    fun initialize() {
        notification.ensureChannel()
        PlaybackWidget.refresh(context, null)
    }

    fun registerSessionArtworkHeaders(session: NativePlaybackSession?, artUri: String? = session?.artUri) {
        if (session == null) return
        val origin = artworkOriginKey(artUri) ?: return
        val headers = session.artworkHttpHeadersForOrigin(origin, ::artworkOriginKey)
        if (headers.isNotEmpty()) {
            artworkLoader.registerRemoteHeaders(artUri, headers)
        }
    }

    private fun artworkFor(uri: String?, session: NativePlaybackSession? = null): Bitmap? {
        if (privatePlayback()) return null
        registerSessionArtworkHeaders(session, uri)
        artworkLoader.requestIfNeeded(uri)
        return artworkLoader.peekCached(uri)
    }

    override val hasPlaybackToKeepAlive: Boolean get() = shouldKeepAlive()
    override val playbackSuspended: Boolean get() = isSuspended()
    override val hasActiveUiListeners: Boolean get() = hasUiListeners()
    override val hasPausedNotification: Boolean get() = pausedSession != null

    override fun onIdleStop() = onIdle()
    override fun onActiveSync() = onActive()
    override fun onSyncStateChanged() {
        syncWakeLocks()
        if (!isForegroundStarted() && pausedSession == null && !isPlayingOrRecovering()) {
            val active = widgetState
            val keepIdle = active != null &&
                PlaybackWidget.hasInstances(context) &&
                foregroundSession()?.let { it.sessionId == active.sessionId && !it.path.isNullOrBlank() } == true
            if (!keepIdle) publishWidget(null)
        }
    }

    override fun isForegroundNotificationPosted(): Boolean? =
        if (isPlayingOrRecovering()) notification.isPosted() else null

    override fun logInfo(message: String) = info(message, foregroundSession())

    override fun logWarn(message: String, error: Throwable) = warn(message, foregroundSession(), error)

    override fun playbackSignature(): String? {
        if (!isForegroundStarted() && !isPlayingOrRecovering()) return null
        val session = foregroundSession() ?: return null
        val artwork = artworkFor(session.artUri, session)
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
        val artwork = artworkFor(paused.artUri, lookupSession(paused.sessionId))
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
        val artwork = artworkFor(session?.artUri, session)
        val mediaSession = mediaSessionHost().ensure()
        val intended = session?.let { isPlaybackIntended(it.sessionId) } == true
        if (initial) {
            notification.startPlayback(session, mediaSession, intended, artwork)
        } else {
            notification.updatePlayback(session, mediaSession, intended, artwork)
        }
        publishWidget(session?.let {
            PlaybackWidgetState(
                sessionId = it.sessionId,
                title = it.title,
                subtitle = null,
                artwork = artwork,
                playing = intended || it.playerOrNull()?.let { player -> player.isPlaying || player.playWhenReady } == true,
                previous = it.hasPreviousMediaItem(),
                next = it.hasNextMediaItem(),
                path = it.path,
                workSubtitle = it.subtitle?.trim()?.takeIf(String::isNotEmpty)
            )
        })
    }

    override fun startBootstrapForeground() {
        val host = mediaSessionHost()
        host.ensureBootstrap()
        notification.startBootstrap(host.current())
    }

    override fun stopForeground(wasStarted: Boolean) {
        publishWidget(null)
        notification.stop(wasStarted)
    }

    override fun demoteToPausedNotification(wasStarted: Boolean) {
        if (pausedSession == null) stopForeground(wasStarted) else showPaused(wasStarted)
    }

    override fun updatePausedNotification() = showPaused(wasForeground = false)

    private fun showPaused(wasForeground: Boolean) {
        val paused = pausedSession ?: return
        val artwork = artworkFor(paused.artUri, lookupSession(paused.sessionId))
        notification.showPaused(paused, attachPaused(paused), wasForeground, artwork)
        publishWidget(
            PlaybackWidgetState(
                sessionId = paused.sessionId,
                title = paused.title,
                subtitle = null,
                artwork = artwork,
                playing = false,
                previous = paused.hasPrevious,
                next = paused.hasNext,
                path = paused.path,
                workSubtitle = paused.subtitle?.trim()?.takeIf(String::isNotEmpty)
            )
        )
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
            NATIVE_PLAYBACK_TRANSPORT_SEEK_BACKWARD,
            NATIVE_PLAYBACK_TRANSPORT_SEEK_FORWARD -> {
                val deltaMs = if (command == NATIVE_PLAYBACK_TRANSPORT_SEEK_FORWARD) 10_000L else -10_000L
                val player = target.playerOrNull()
                val currentPos = player?.currentPosition?.takeIf { it >= 0L }
                    ?: pausedSession?.takeIf { it.sessionId == sessionId }?.positionMs
                    ?: 0L
                val durationMs = player?.duration?.takeIf { it > 0L }
                    ?: pausedSession?.takeIf { it.sessionId == sessionId }?.durationMs?.takeIf { it > 0L }
                val nextPos = (currentPos + deltaMs).let { candidate ->
                    if (durationMs != null) candidate.coerceIn(0L, durationMs)
                    else candidate.coerceAtLeast(0L)
                }
                val updated = seek(sessionId, nextPos)
                if (isPausedTarget && updated != null) {
                    updatePausedSession(updated)
                }
            }
        }
    }

    fun attachPaused(paused: PausedNotificationSession): MediaSession? =
        mediaSessionHost().attachPaused(
            original = paused,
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
        registerSessionArtworkHeaders(lookupSession(sessionId), artwork)
        mediaSessionHost().updatePausedSnapshot(updated)
        artworkLoader.requestIfNeeded(artwork)
        return true
    }
}
