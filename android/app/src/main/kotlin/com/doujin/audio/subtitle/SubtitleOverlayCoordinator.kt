package com.doujin.audio.subtitle

import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.net.Uri
import android.os.Build
import android.os.IBinder
import android.provider.Settings

internal fun canDrawSubtitleOverlays(context: Context): Boolean =
    Build.VERSION.SDK_INT < Build.VERSION_CODES.M || Settings.canDrawOverlays(context)

internal data class SubtitleOverlayStyle(
    val fontSize: Float,
    val backgroundColor: String,
    val textColor: String,
    val fontFamily: String = "",
    val borderDepth: Float = 0.5f
)

internal data class SubtitleOverlayEntry(val text: String, val source: String?)

internal class SubtitleOverlayCoordinator(
    context: Context
) {
    private val appContext: Context = try {
        context.applicationContext ?: context
    } catch (_: NullPointerException) {
        context
    }
    private var service: SubtitleOverlayService? = null
    private var connection: ServiceConnection? = null
    private var pendingContent: List<SubtitleOverlayEntry>? = null
    private var pendingStyle: SubtitleOverlayStyle? = null
    private val pendingStartResults = mutableListOf<(Boolean) -> Unit>()

    private fun newConnection() = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
            if (connection !== this) return
            val boundService = (binder as? SubtitleOverlayService.LocalBinder)?.getService()
            if (boundService == null || !canDrawOverlays() || !boundService.ensureOverlayAttached()) {
                dispose()
                return
            }
            service = boundService
            applyPendingState()
            finishStarts(true)
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            if (connection === this) dispose()
        }

        override fun onBindingDied(name: ComponentName?) = onServiceDisconnected(name)
        override fun onNullBinding(name: ComponentName?) = onServiceDisconnected(name)
    }

    private fun finishStarts(attached: Boolean) {
        val results = pendingStartResults.toList()
        pendingStartResults.clear()
        results.forEach { it(attached) }
    }

    fun canDrawOverlays(): Boolean = canDrawSubtitleOverlays(appContext)

    fun openOverlaySettings(): Boolean {
        val intent = Intent(
            Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
            Uri.parse("package:${appContext.packageName}")
        ).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK
        }
        return try {
            appContext.startActivity(intent)
            true
        } catch (error: ActivityNotFoundException) {
            throw IllegalStateException("Unable to open overlay permission settings.", error)
        } catch (error: SecurityException) {
            throw IllegalStateException("Unable to open overlay permission settings.", error)
        }
    }

    fun start(onResult: (Boolean) -> Unit) {
        if (!canDrawOverlays()) {
            stop()
            onResult(false)
            return
        }
        val existingService = service
        if (existingService != null) {
            if (!existingService.ensureOverlayAttached()) {
                stop()
                onResult(false)
                return
            }
            applyPendingState()
            onResult(true)
            return
        }
        if (connection != null) {
            pendingStartResults += onResult
            return
        }
        val intent = Intent(appContext, SubtitleOverlayService::class.java)
        val nextConnection = newConnection()
        connection = nextConnection
        pendingStartResults += onResult
        val bound = try {
            appContext.bindService(intent, nextConnection, Context.BIND_AUTO_CREATE)
        } catch (error: RuntimeException) {
            if (connection !== nextConnection) return
            pendingStartResults.remove(onResult)
            dispose()
            throw IllegalStateException("Unable to bind subtitle overlay service.", error)
        }
        if (!bound && connection === nextConnection) dispose()
    }

    fun stop() {
        pendingContent = null
        dispose()
    }

    fun updateSubtitle(content: List<SubtitleOverlayEntry>) {
        pendingContent = content
        service?.updateSubtitle(content)
    }

    fun updateStyle(style: SubtitleOverlayStyle) {
        pendingStyle = style
        service?.setStyle(
            style.fontSize,
            style.backgroundColor,
            style.textColor,
            style.fontFamily,
            style.borderDepth
        )
    }

    fun dispose() {
        val previous = connection
        connection = null
        service = null
        if (previous != null) {
            try {
                appContext.unbindService(previous)
            } catch (_: IllegalArgumentException) {
                // A rejected bind may have no registration to release.
            } finally {
                finishStarts(false)
            }
        }
    }

    private fun applyPendingState() {
        val currentService = service ?: return
        pendingStyle?.let { style ->
            currentService.setStyle(
                style.fontSize, 
                style.backgroundColor, 
                style.textColor,
                style.fontFamily,
                style.borderDepth
            )
        }
        pendingContent?.let(currentService::updateSubtitle)
    }
}
