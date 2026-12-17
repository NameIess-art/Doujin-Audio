package com.doujin.audio.player.service

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.util.Log
import androidx.core.content.ContextCompat

internal const val EXTRA_REQUIRE_FOREGROUND_BOOTSTRAP = "require_foreground_bootstrap"
internal const val EXTRA_INTERNAL_START_TOKEN = "internal_start_token"
internal const val EXTRA_TRANSPORT_COMMAND = "transport_command"

internal fun playbackTransportIntent(
    context: Context, token: String, command: String, sessionId: String
) = Intent(context, NativePlaybackService::class.java).apply {
    action = nativePlaybackTransportAction
    data = Uri.Builder().scheme("doujin-playback").appendPath(command).appendPath(sessionId).build()
    putExtra(EXTRA_INTERNAL_START_TOKEN, token)
    putExtra(EXTRA_TRANSPORT_COMMAND, command)
}

internal fun startNativePlaybackService(
    context: Context,
    token: String,
    requireForegroundBootstrap: Boolean,
    controller: () -> NativePlaybackService?
): NativePlaybackService? {
    controller()?.let { return it }
    val intent = Intent(context.applicationContext, NativePlaybackService::class.java).apply {
        action = nativePlaybackStartAction
        putExtra(EXTRA_INTERNAL_START_TOKEN, token)
        putExtra(EXTRA_REQUIRE_FOREGROUND_BOOTSTRAP, requireForegroundBootstrap)
    }
    try {
        if (requireForegroundBootstrap) {
            ContextCompat.startForegroundService(context.applicationContext, intent)
        } else {
            context.applicationContext.startService(intent)
        }
    } catch (initialError: Exception) {
        try {
            intent.putExtra(EXTRA_REQUIRE_FOREGROUND_BOOTSTRAP, true)
            ContextCompat.startForegroundService(context.applicationContext, intent)
        } catch (foregroundError: Exception) {
            Log.w(
                "NativePlaybackService",
                "Unable to start native playback service",
                foregroundError
            )
            foregroundError.addSuppressed(initialError)
        }
    }
    return controller()
}

internal fun runPlaybackShutdownActions(actions: Iterable<() -> Any?>): Throwable? {
    var firstFailure: Throwable? = null
    actions.forEach { action ->
        try {
            action()
        } catch (error: Throwable) {
            if (firstFailure == null) firstFailure = error
        }
    }
    return firstFailure
}
