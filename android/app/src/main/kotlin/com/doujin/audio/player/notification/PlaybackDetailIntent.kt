package com.doujin.audio.player.notification

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import com.doujin.audio.MainActivity

internal object PlaybackDetailIntent {
    private const val OPEN = "com.doujin.audio.OPEN_PLAYBACK_DETAIL"
    private const val SESSION = "playbackSessionId"

    fun create(context: Context, sessionId: String?): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            if (sessionId == null) {
                action = Intent.ACTION_MAIN
                addCategory(Intent.CATEGORY_LAUNCHER)
            } else {
                action = OPEN
                // Extras alone do not distinguish PendingIntents for different sessions.
                addCategory("$OPEN.$sessionId")
                putExtra(SESSION, sessionId)
            }
        }
        return PendingIntent.getActivity(context, 0, intent, PendingIntent.FLAG_IMMUTABLE)
    }

    fun read(intent: Intent?): String? {
        if (intent?.action != OPEN || intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return null
        return intent.getStringExtra(SESSION)?.takeIf { it.isNotBlank() && intent.hasCategory("$OPEN.$it") }
    }
}
