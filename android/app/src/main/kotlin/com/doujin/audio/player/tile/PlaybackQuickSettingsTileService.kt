package com.doujin.audio.player.tile

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import androidx.annotation.RequiresApi
import com.doujin.audio.MainActivity
import com.doujin.audio.R
import com.doujin.audio.player.notification.NativePlaybackNotificationHost
import com.doujin.audio.player.notification.PlaybackDetailIntent
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_PAUSE
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_PLAY
import com.doujin.audio.player.service.NativePlaybackService
import com.doujin.audio.player.session.NativePlaybackSession
import java.util.concurrent.ConcurrentHashMap

internal data class QuickSettingsTileSnapshot(
    val hasSession: Boolean,
    val isPlaying: Boolean,
    val title: String?,
    val privatePlayback: Boolean
)

@RequiresApi(Build.VERSION_CODES.N)
class PlaybackQuickSettingsTileService : TileService() {
    private val mainHandler by lazy { Handler(Looper.getMainLooper()) }
    private val listenerId = "qs_tile_${System.identityHashCode(this)}"

    companion object {
        private val listeners = ConcurrentHashMap<String, () -> Unit>()

        internal fun addListener(ownerId: String, listener: () -> Unit) {
            listeners[ownerId] = listener
        }

        internal fun removeListener(ownerId: String) {
            listeners.remove(ownerId)
        }

        internal fun notifyListeners() {
            listeners.values.forEach { listener ->
                runCatching { listener() }
            }
        }

        internal fun buildSnapshot(
            active: NativePlaybackSession?,
            pausedTitle: String?,
            fallbackSession: NativePlaybackSession?,
            isPlaybackIntended: (String) -> Boolean,
            privatePlayback: Boolean
        ): QuickSettingsTileSnapshot {
            val isPlaying = active != null && (
                isPlaybackIntended(active.sessionId) ||
                    active.playerOrNull()?.let { it.isPlaying || it.playWhenReady } == true
                )
            val title = active?.title ?: pausedTitle ?: fallbackSession?.title
            return QuickSettingsTileSnapshot(
                hasSession = active != null || pausedTitle != null || fallbackSession != null,
                isPlaying = isPlaying,
                title = title,
                privatePlayback = privatePlayback
            )
        }

        internal fun togglePrimary(
            context: Context,
            active: NativePlaybackSession?,
            pausedSessionId: String?,
            isPlaybackIntended: (String) -> Boolean,
            notificationHost: NativePlaybackNotificationHost
        ): Boolean {
            val targetId = active?.sessionId ?: pausedSessionId ?: return false
            val isPlaying = active != null && (
                isPlaybackIntended(active.sessionId) ||
                    active.playerOrNull()?.let { it.isPlaying || it.playWhenReady } == true
                )
            val command = if (isPlaying) NATIVE_PLAYBACK_TRANSPORT_PAUSE else NATIVE_PLAYBACK_TRANSPORT_PLAY
            notificationHost.handleTransport(command, targetId)
            requestSync(context)
            return true
        }

        fun requestSync(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
            if (Build.FINGERPRINT == "robolectric") return
            runCatching {
                requestListeningState(
                    context.applicationContext,
                    ComponentName(context.applicationContext, PlaybackQuickSettingsTileService::class.java)
                )
            }
        }
    }

    override fun onStartListening() {
        super.onStartListening()
        addListener(listenerId) {
            mainHandler.post { runCatching { syncTile() } }
        }
        syncTile()
    }

    override fun onStopListening() {
        removeListener(listenerId)
        super.onStopListening()
    }

    override fun onDestroy() {
        removeListener(listenerId)
        super.onDestroy()
    }

    override fun onClick() {
        super.onClick()
        val toggled = NativePlaybackService.controller()?.togglePrimaryFromQuickSettings() == true
        if (toggled) {
            syncTile()
            return
        }
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            action = PlaybackDetailIntent.SHORTCUT_RESUME_ACTION
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_SINGLE_TOP or
                Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                val pending = PendingIntent.getActivity(
                    this,
                    11079,
                    launchIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
                startActivityAndCollapse(pending)
            } else {
                startActivityAndCollapseLegacy(launchIntent)
            }
        }
    }

    @SuppressLint("StartActivityAndCollapseDeprecated")
    @Suppress("DEPRECATION")
    private fun startActivityAndCollapseLegacy(intent: Intent) {
        startActivityAndCollapse(intent)
    }

    private fun syncTile() {
        val tile = qsTile ?: return
        val snapshot = NativePlaybackService.controller()?.quickSettingsTileSnapshot()
        if (snapshot == null || !snapshot.hasSession) {
            tile.state = Tile.STATE_INACTIVE
            tile.label = getString(R.string.qs_tile_playback)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                tile.subtitle = getString(R.string.qs_tile_resume)
            }
            tile.updateTile()
            return
        }
        tile.state = if (snapshot.isPlaying) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        val visibleTitle = snapshot.title?.takeUnless { snapshot.privatePlayback }
            ?.trim()?.takeIf { it.isNotEmpty() }
        tile.label = visibleTitle ?: getString(R.string.qs_tile_playback)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = getString(
                if (snapshot.isPlaying) R.string.qs_tile_playing else R.string.qs_tile_paused
            )
        }
        tile.updateTile()
    }
}
