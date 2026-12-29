package com.doujin.audio.player.notification

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import com.doujin.audio.MainActivity

internal object PlaybackDetailIntent {
    private const val OPEN = "com.doujin.audio.OPEN_PLAYBACK_DETAIL"
    private const val SESSION = "playbackSessionId"
    const val SHORTCUT_RESUME_ACTION = "com.doujin.audio.SHORTCUT_RESUME"
    const val SHORTCUT_TIMER_ACTION = "com.doujin.audio.SHORTCUT_TIMER"
    const val SHORTCUT_BEDTIME_ACTION = "com.doujin.audio.SHORTCUT_BEDTIME"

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
        if (intent == null || intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return null
        return when (intent.action) {
            OPEN -> intent.getStringExtra(SESSION)?.takeIf {
                it.isNotBlank() && intent.hasCategory("$OPEN.$it")
            }
            SHORTCUT_RESUME_ACTION -> "shortcut:resume"
            SHORTCUT_TIMER_ACTION -> "shortcut:timer"
            SHORTCUT_BEDTIME_ACTION -> "shortcut:bedtime"
            else -> null
        }
    }
}
