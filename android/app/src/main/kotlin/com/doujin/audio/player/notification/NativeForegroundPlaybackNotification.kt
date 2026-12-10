package com.doujin.audio.player.notification

import com.doujin.audio.R
import com.doujin.audio.MainActivity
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
import com.doujin.audio.player.session.NativePlaybackSession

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
    private val transportIntent: (String, String) -> Intent
) {
    internal companion object {
        const val CHANNEL_ID = "com.doujin.audio.channel.playback"
        const val NOTIFICATION_ID = 1107
        const val REQUEST_CODE_PREVIOUS = 11071
        const val REQUEST_CODE_PLAY_PAUSE = 11072
        const val REQUEST_CODE_NEXT = 11073
        const val REQUEST_CODE_DISMISS = 11074
    }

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
        return "playback:${session.sessionId}:$mediaSessionIdentity:$attachedToPlayer:$isPlaying:" +
            "$hasPrevious:$hasNext:${session.title}:${session.subtitle.orEmpty()}:" +
            "${session.artUri.orEmpty()}:$hasArtwork"
    }

    fun pausedSignature(
        paused: PausedNotificationSession,
        mediaSession: MediaSession?,
        hasArtwork: Boolean
    ): String {
        val mediaSessionIdentity = mediaSession?.let(System::identityHashCode) ?: 0
        return "paused:${paused.sessionId}:$mediaSessionIdentity:" +
            "${paused.hasPrevious}:${paused.hasNext}:${paused.title}:" +
            "${paused.subtitle.orEmpty()}:${paused.artUri.orEmpty()}:$hasArtwork"
    }

    fun startPlayback(
        session: NativePlaybackSession?,
        mediaSession: MediaSession?,
        playbackIntended: Boolean = false,
        artwork: Bitmap? = null
    ) {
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
        val manager = service.getSystemService(NotificationManager::class.java) ?: return
        manager.notify(
            NOTIFICATION_ID,
            buildPlaybackNotification(
                session = session,
                mediaSession = mediaSession,
                playbackIntended = playbackIntended,
                artwork = artwork
            )
        )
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
            subtitle = session?.subtitle,
            isPlaying = isPlaying,
            ongoing = true,
            hasPrevious = session?.hasPreviousMediaItem() == true,
            hasNext = session?.hasNextMediaItem() == true,
            previousIntent = sessionId?.let { transportPendingIntent(NATIVE_PLAYBACK_TRANSPORT_PREVIOUS, it, REQUEST_CODE_PREVIOUS) },
            playPauseIntent = sessionId?.let {
                val command = if (isPlaying) NATIVE_PLAYBACK_TRANSPORT_PAUSE else NATIVE_PLAYBACK_TRANSPORT_PLAY
                transportPendingIntent(command, it, REQUEST_CODE_PLAY_PAUSE)
            },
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
            ServiceCompat.stopForeground(service, ServiceCompat.STOP_FOREGROUND_DETACH)
        }
        val manager = service.getSystemService(NotificationManager::class.java) ?: return
        runCatching {
            val notification = buildNotification(
                mediaSession = mediaSession,
                title = paused.title,
                subtitle = paused.subtitle,
                isPlaying = false,
                ongoing = false,
                hasPrevious = paused.hasPrevious,
                hasNext = paused.hasNext,
                previousIntent = transportPendingIntent(NATIVE_PLAYBACK_TRANSPORT_PREVIOUS, paused.sessionId, REQUEST_CODE_PREVIOUS),
                playPauseIntent = transportPendingIntent(NATIVE_PLAYBACK_TRANSPORT_PLAY, paused.sessionId, REQUEST_CODE_PLAY_PAUSE),
                nextIntent = transportPendingIntent(NATIVE_PLAYBACK_TRANSPORT_NEXT, paused.sessionId, REQUEST_CODE_NEXT),
                deleteIntent = transportPendingIntent(NATIVE_PLAYBACK_TRANSPORT_DISMISS, paused.sessionId, REQUEST_CODE_DISMISS),
                artwork = artwork
            )
            manager.notify(NOTIFICATION_ID, notification)
        }
    }

    fun startBootstrap(mediaSession: MediaSession?) =
        startForeground(buildNotification(mediaSession = mediaSession))

    private fun startForeground(notification: Notification) = ServiceCompat.startForeground(
        service,
        NOTIFICATION_ID,
        notification,
        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
    )

    fun stop(wasStarted: Boolean) {
        if (wasStarted) {
            ServiceCompat.stopForeground(service, ServiceCompat.STOP_FOREGROUND_REMOVE)
        }
        service.getSystemService(NotificationManager::class.java)?.cancel(NOTIFICATION_ID)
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
        return PendingIntent.getService(
            service.applicationContext,
            requestCode,
            transportIntent(command, sessionId),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    // Android requires a MediaStyle foreground notification bound to the active MediaSession
    // with transport actions so SystemUI, lockscreen controls, and OEM power managers
    // consistently recognize the service as active media playback during screen-off.
    internal fun buildNotification(
        mediaSession: MediaSession? = null,
        title: String? = null,
        subtitle: String? = null,
        isPlaying: Boolean = false,
        ongoing: Boolean = true,
        hasPrevious: Boolean = false,
        hasNext: Boolean = false,
        previousIntent: PendingIntent? = null,
        playPauseIntent: PendingIntent? = null,
        nextIntent: PendingIntent? = null,
        deleteIntent: PendingIntent? = null,
        artwork: Bitmap? = null
    ): Notification {
        val resolvedTitle = title?.trim()?.takeIf { it.isNotEmpty() }
            ?: resolveString(R.string.app_name, "Doujin Audio")
        val resolvedSubtitle = subtitle?.trim()?.takeIf { it.isNotEmpty() }
            ?: resolveString(R.string.keep_alive_playback_active, "Background playback active")
        val builder = NotificationCompat.Builder(service, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_playback)
            .setContentTitle(resolvedTitle)
            .setContentText(resolvedSubtitle)
            .setCategory(NotificationCompat.CATEGORY_TRANSPORT)
            .setContentIntent(launchPendingIntent())
            .setShowWhen(false)
            .setOngoing(ongoing)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
        if (artwork != null && !artwork.isRecycled) {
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

    private fun launchPendingIntent(): PendingIntent {
        val launchIntent = Intent(service, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        return PendingIntent.getActivity(
            service, 0, launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }
}
