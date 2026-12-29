package com.doujin.audio.player.tile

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
import com.doujin.audio.player.notification.PlaybackDetailIntent
import com.doujin.audio.player.service.NativePlaybackService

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
        NativePlaybackService.addQuickSettingsListener(listenerId) {
            mainHandler.post { runCatching { syncTile() } }
        }
        syncTile()
    }

    override fun onStopListening() {
        NativePlaybackService.removeQuickSettingsListener(listenerId)
        super.onStopListening()
    }

    override fun onDestroy() {
        NativePlaybackService.removeQuickSettingsListener(listenerId)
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
                @Suppress("DEPRECATION")
                startActivityAndCollapse(launchIntent)
            }
        }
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
