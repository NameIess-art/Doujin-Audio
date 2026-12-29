package com.doujin.audio.player.notification

import com.doujin.audio.R
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.os.Build
import androidx.annotation.OptIn
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaStyleNotificationHelper
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_DISMISS
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_NEXT
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_PAUSE
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_PLAY
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_PREVIOUS
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_SEEK_BACKWARD
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_SEEK_FORWARD
import com.doujin.audio.player.session.NativePlaybackSession
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong

internal data class PausedNotificationSession(
    val sessionId: String,
    val path: String?,
    val title: String,
    val subtitle: String?,
    val artUri: String?,
    val hasPrevious: Boolean,
    val hasNext: Boolean,
    val positionMs: Long = 0L,
    val durationMs: Long? = null
)

@OptIn(UnstableApi::class)
internal class NativeForegroundPlaybackNotification(
    private val service: Service,
    private val privatePlayback: () -> Boolean = { false },
    private val subtitleFor: (String, String?) -> String? = { _, _ -> null },
    private val transportIntent: (String, String) -> Intent
) {
    internal companion object {
        const val CHANNEL_ID = "com.doujin.audio.channel.playback"
        const val NOTIFICATION_ID = 1107
        const val REQUEST_CODE_PREVIOUS = 11071
        const val REQUEST_CODE_PLAY_PAUSE = 11072
        const val REQUEST_CODE_NEXT = 11073
        const val REQUEST_CODE_DISMISS = 11074
        const val REQUEST_CODE_SEEK_BACKWARD = 11075
        const val REQUEST_CODE_SEEK_FORWARD = 11076

        private val notifyExecutor = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "doujin-notification-notify").apply { isDaemon = true }
        }
    }

    private data class CachedTransportIntent(
        val command: String,
        val sessionId: String,
        val pendingIntent: PendingIntent
    )

    private val transportIntentCache = HashMap<Int, CachedTransportIntent>(4)
    private var cachedContentSessionId: String? = null
    private var hasCachedContentIntent = false
    private var cachedContentIntent: PendingIntent? = null

    private val notifyGeneration = AtomicLong(0L)
    private val asyncNotifyLock = Any()
    private var pendingAsyncNotification: Pair<Long, Notification>? = null
    private var asyncNotifyScheduled = false

    fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = service.getSystemService(NotificationManager::class.java)
            ?: return
        manager.createNotificationChannel(
            NotificationChannel(
                CHANNEL_ID,
                resolveString(R.string.playback_notification_channel_name, "Background playback"),
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = resolveString(
                    R.string.playback_notification_channel_description,
                    "Required for background playback"
                )
                setShowBadge(false)
            }
        )
    }

    fun signature(
        session: NativePlaybackSession,
        mediaSession: MediaSession?,
        attachedToPlayer: Boolean,
        playbackIntended: Boolean = false,
        hasArtwork: Boolean = false
    ): String {
        val isPlaying = playbackIntended ||
            session.playerOrNull()?.let { it.isPlaying || it.playWhenReady } == true
        val hasPrevious = session.hasPreviousMediaItem()
        val hasNext = session.hasNextMediaItem()
        val mediaSessionIdentity = mediaSession?.let(System::identityHashCode) ?: 0
        return "playback:${privatePlayback()}:${session.sessionId}:$mediaSessionIdentity:$attachedToPlayer:$isPlaying:" +
            "$hasPrevious:$hasNext:${session.path}:${session.title}:${session.subtitle.orEmpty()}:" +
            "${subtitleFor(session.sessionId, session.path).orEmpty()}:${session.artUri.orEmpty()}:$hasArtwork"
    }

    fun pausedSignature(
        paused: PausedNotificationSession,
        mediaSession: MediaSession?,
        hasArtwork: Boolean
    ): String {
        val mediaSessionIdentity = mediaSession?.let(System::identityHashCode) ?: 0
        return "paused:${privatePlayback()}:${paused.sessionId}:$mediaSessionIdentity:" +
            "${paused.hasPrevious}:${paused.hasNext}:${paused.title}:${paused.subtitle.orEmpty()}:" +
            "${paused.path}:${subtitleFor(paused.sessionId, paused.path).orEmpty()}:${paused.artUri.orEmpty()}:$hasArtwork"
    }

    fun startPlayback(
        session: NativePlaybackSession?,
        mediaSession: MediaSession?,
        playbackIntended: Boolean = false,
        artwork: Bitmap? = null
    ) {
        notifyGeneration.incrementAndGet()
        synchronized(asyncNotifyLock) {
            pendingAsyncNotification = null
        }
        startForeground(
            buildPlaybackNotification(
                session = session,
                mediaSession = mediaSession,
                playbackIntended = playbackIntended,
                artwork = artwork
            )
        )
    }

    fun updatePlayback(
        session: NativePlaybackSession?,
        mediaSession: MediaSession?,
        playbackIntended: Boolean = false,
        artwork: Bitmap? = null
    ) {
        val notification = buildPlaybackNotification(
            session = session,
            mediaSession = mediaSession,
            playbackIntended = playbackIntended,
            artwork = artwork
        )
        postNotification(notification)
    }

    private fun buildPlaybackNotification(
        session: NativePlaybackSession?,
        mediaSession: MediaSession?,
        playbackIntended: Boolean,
        artwork: Bitmap?
    ): Notification {
        val isPlaying = playbackIntended ||
            session?.playerOrNull()?.let { it.isPlaying || it.playWhenReady } == true
        val sessionId = session?.sessionId
        return buildNotification(
            mediaSession = mediaSession,
            title = session?.title,
            sessionId = sessionId,
            subtitle = session?.let { subtitleFor(it.sessionId, it.path) },
            isPlaying = isPlaying,
            ongoing = true,
            hasPrevious = session?.hasPreviousMediaItem() == true,
            hasNext = session?.hasNextMediaItem() == true,
            previousIntent = sessionId?.let { transportPendingIntent(NATIVE_PLAYBACK_TRANSPORT_PREVIOUS, it, REQUEST_CODE_PREVIOUS) },
            seekBackwardIntent = sessionId?.let { transportPendingIntent(NATIVE_PLAYBACK_TRANSPORT_SEEK_BACKWARD, it, REQUEST_CODE_SEEK_BACKWARD) },
            playPauseIntent = sessionId?.let {
                val command = if (isPlaying) NATIVE_PLAYBACK_TRANSPORT_PAUSE else NATIVE_PLAYBACK_TRANSPORT_PLAY
                transportPendingIntent(command, it, REQUEST_CODE_PLAY_PAUSE)
            },
            seekForwardIntent = sessionId?.let { transportPendingIntent(NATIVE_PLAYBACK_TRANSPORT_SEEK_FORWARD, it, REQUEST_CODE_SEEK_FORWARD) },
            nextIntent = sessionId?.let { transportPendingIntent(NATIVE_PLAYBACK_TRANSPORT_NEXT, it, REQUEST_CODE_NEXT) },
            deleteIntent = null,
            artwork = artwork
        )
    }

    fun showPaused(
        paused: PausedNotificationSession,
        mediaSession: MediaSession?,
        wasForeground: Boolean,
        artwork: Bitmap? = null
    ) {
        if (wasForeground) {
            notifyGeneration.incrementAndGet()
            synchronized(asyncNotifyLock) {
                pendingAsyncNotification = null
            }
            ServiceCompat.stopForeground(service, ServiceCompat.STOP_FOREGROUND_DETACH)
        }
        runCatching {
            val notification = buildNotification(
                mediaSession = mediaSession,
                title = paused.title,
                sessionId = paused.sessionId,
                subtitle = subtitleFor(paused.sessionId, paused.path),
                isPlaying = false,
                ongoing = false,
                hasPrevious = paused.hasPrevious,
                hasNext = paused.hasNext,
                previousIntent = transportPendingIntent(NATIVE_PLAYBACK_TRANSPORT_PREVIOUS, paused.sessionId, REQUEST_CODE_PREVIOUS),
                seekBackwardIntent = transportPendingIntent(NATIVE_PLAYBACK_TRANSPORT_SEEK_BACKWARD, paused.sessionId, REQUEST_CODE_SEEK_BACKWARD),
                playPauseIntent = transportPendingIntent(NATIVE_PLAYBACK_TRANSPORT_PLAY, paused.sessionId, REQUEST_CODE_PLAY_PAUSE),
                seekForwardIntent = transportPendingIntent(NATIVE_PLAYBACK_TRANSPORT_SEEK_FORWARD, paused.sessionId, REQUEST_CODE_SEEK_FORWARD),
                nextIntent = transportPendingIntent(NATIVE_PLAYBACK_TRANSPORT_NEXT, paused.sessionId, REQUEST_CODE_NEXT),
                deleteIntent = transportPendingIntent(NATIVE_PLAYBACK_TRANSPORT_DISMISS, paused.sessionId, REQUEST_CODE_DISMISS),
                artwork = artwork
            )
            if (wasForeground) {
                service.getSystemService(NotificationManager::class.java)?.notify(NOTIFICATION_ID, notification)
            } else {
                postNotification(notification)
            }
        }
    }

    fun startBootstrap(mediaSession: MediaSession?) {
        notifyGeneration.incrementAndGet()
        synchronized(asyncNotifyLock) {
            pendingAsyncNotification = null
        }
        startForeground(buildNotification(
            mediaSession = mediaSession,
            subtitle = resolveString(R.string.keep_alive_playback_active, "Background playback active")
        ))
    }

    private fun startForeground(notification: Notification) = ServiceCompat.startForeground(
        service,
        NOTIFICATION_ID,
        notification,
        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
    )

    fun stop(wasStarted: Boolean) {
        val stopGeneration = notifyGeneration.incrementAndGet()
        synchronized(asyncNotifyLock) {
            pendingAsyncNotification = null
        }
        if (wasStarted) {
            ServiceCompat.stopForeground(service, ServiceCompat.STOP_FOREGROUND_REMOVE)
        }
        val manager = service.getSystemService(NotificationManager::class.java)
        manager?.cancel(NOTIFICATION_ID)
        if (Build.FINGERPRINT != "robolectric" && manager != null) {
            // Drain behind any in-flight async notify() so a racing background IPC
            // can never leave a stale notification after stop().
            notifyExecutor.execute {
                if (notifyGeneration.get() == stopGeneration) {
                    runCatching { manager.cancel(NOTIFICATION_ID) }
                }
            }
        }
    }

    private fun postNotification(notification: Notification) {
        val manager = service.getSystemService(NotificationManager::class.java) ?: return
        val generation = notifyGeneration.incrementAndGet()
        if (Build.FINGERPRINT == "robolectric") {
            runCatching { manager.notify(NOTIFICATION_ID, notification) }
            return
        }
        val shouldSubmit: Boolean
        synchronized(asyncNotifyLock) {
            pendingAsyncNotification = generation to notification
            shouldSubmit = !asyncNotifyScheduled
            asyncNotifyScheduled = true
        }
        if (shouldSubmit) {
            notifyExecutor.execute { drainAsyncNotifications(manager) }
        }
    }

    private fun drainAsyncNotifications(manager: NotificationManager) {
        while (true) {
            val next = synchronized(asyncNotifyLock) {
                val item = pendingAsyncNotification
                pendingAsyncNotification = null
                if (item == null) {
                    asyncNotifyScheduled = false
                }
                item
            } ?: return
            val (generation, notification) = next
            if (notifyGeneration.get() != generation) continue
            runCatching { manager.notify(NOTIFICATION_ID, notification) }
        }
    }

    fun isPosted(): Boolean? {
        return try {
            val manager = service.getSystemService(NotificationManager::class.java) ?: return null
            if (!manager.areNotificationsEnabled()) return null
            manager.activeNotifications.any { it.id == NOTIFICATION_ID }
        } catch (_: Exception) {
            null
        }
    }

    private fun transportPendingIntent(command: String, sessionId: String, requestCode: Int): PendingIntent {
        val cached = transportIntentCache[requestCode]
        if (cached != null && cached.command == command && cached.sessionId == sessionId) {
            return cached.pendingIntent
        }
        return PendingIntent.getService(
            service.applicationContext,
            requestCode,
            transportIntent(command, sessionId),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        ).also { pending ->
            transportIntentCache[requestCode] = CachedTransportIntent(command, sessionId, pending)
        }
    }

    private fun contentPendingIntent(sessionId: String?): PendingIntent {
        val existing = cachedContentIntent
        if (hasCachedContentIntent && existing != null && cachedContentSessionId == sessionId) {
            return existing
        }
        return PlaybackDetailIntent.create(service, sessionId).also { pending ->
            cachedContentSessionId = sessionId
            cachedContentIntent = pending
            hasCachedContentIntent = true
        }
    }

    // Android requires a MediaStyle foreground notification bound to the active MediaSession
    // with transport actions so SystemUI, lockscreen controls, and OEM power managers
    // consistently recognize the service as active media playback during screen-off.
    internal fun buildNotification(
        sessionId: String? = null,
        mediaSession: MediaSession? = null,
        title: String? = null,
        subtitle: String? = null,
        isPlaying: Boolean = false,
        ongoing: Boolean = true,
        hasPrevious: Boolean = false,
        hasNext: Boolean = false,
        previousIntent: PendingIntent? = null,
        seekBackwardIntent: PendingIntent? = null,
        playPauseIntent: PendingIntent? = null,
        seekForwardIntent: PendingIntent? = null,
        nextIntent: PendingIntent? = null,
        deleteIntent: PendingIntent? = null,
        artwork: Bitmap? = null
    ): Notification {
        val hideMetadata = privatePlayback()
        val resolvedTitle = title?.takeUnless { hideMetadata }?.trim()?.takeIf { it.isNotEmpty() }
            ?: resolveString(R.string.app_name, "Doujin Audio")
        val resolvedSubtitle = subtitle?.takeUnless { hideMetadata }?.trim()?.takeIf { it.isNotEmpty() }
        val builder = NotificationCompat.Builder(service, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_playback)
            .setContentTitle(resolvedTitle)
            .setContentText(resolvedSubtitle)
            .setCategory(NotificationCompat.CATEGORY_TRANSPORT)
            .setContentIntent(contentPendingIntent(sessionId))
            .setShowWhen(false)
            .setOngoing(ongoing)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setVisibility(
                if (hideMetadata) NotificationCompat.VISIBILITY_PRIVATE
                else NotificationCompat.VISIBILITY_PUBLIC
            )
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
        // Always attach the resolved cover bitmap to the notification in addition
        // to MediaSession metadata so Android 13+ OEM SystemUIs and fallback paths
        // consistently render artwork for both local and online works.
        if (!hideMetadata && artwork != null && !artwork.isRecycled) {
            builder.setLargeIcon(artwork)
        }
        if (!ongoing && deleteIntent != null) {
            builder.setDeleteIntent(deleteIntent)
        }

        val compactActionIndices = mutableListOf<Int>()
        var actionIndex = 0
        if (hasPrevious && previousIntent != null) {
            builder.addAction(
                R.drawable.ic_notification_previous,
                resolveString(R.string.playback_action_previous, "Previous"),
                previousIntent
            )
            compactActionIndices += actionIndex++
        }
        if (seekBackwardIntent != null) {
            builder.addAction(
                R.drawable.ic_notification_replay_10,
                resolveString(R.string.playback_action_seek_backward, "Rewind 10s"),
                seekBackwardIntent
            )
            actionIndex++
        }
        if (playPauseIntent != null) {
            builder.addAction(
                if (isPlaying) R.drawable.ic_notification_pause else R.drawable.ic_notification_play,
                resolveString(
                    if (isPlaying) R.string.playback_action_pause else R.string.playback_action_play,
                    if (isPlaying) "Pause" else "Play"
                ),
                playPauseIntent
            )
            compactActionIndices += actionIndex++
        }
        if (seekForwardIntent != null) {
            builder.addAction(
                R.drawable.ic_notification_forward_10,
                resolveString(R.string.playback_action_seek_forward, "Forward 10s"),
                seekForwardIntent
            )
            actionIndex++
        }
        if (hasNext && nextIntent != null) {
            builder.addAction(
                R.drawable.ic_notification_next,
                resolveString(R.string.playback_action_next, "Next"),
                nextIntent
            )
            compactActionIndices += actionIndex++
        }
        if (mediaSession != null) {
            val style = MediaStyleNotificationHelper.MediaStyle(mediaSession)
            if (compactActionIndices.isNotEmpty()) {
                style.setShowActionsInCompactView(*compactActionIndices.take(3).toIntArray())
            }
            builder.setStyle(style)
        }
        return builder.build()
    }

    private fun resolveString(resId: Int, fallback: String): String =
        runCatching { service.getString(resId) }.getOrDefault(fallback)

}
