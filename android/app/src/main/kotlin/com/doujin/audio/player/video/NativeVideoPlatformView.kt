@file:androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])

package com.doujin.audio.player.video

import com.doujin.audio.R

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.LayoutInflater
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.media3.common.Player
import androidx.media3.ui.PlayerView
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

internal interface NativeVideoOutputHost {
    fun attach(sessionId: String, ownerId: String, output: NativeVideoOutputBinding<Player>, onChanged: () -> Unit)
    fun refresh(sessionId: String, ownerId: String)
    fun detach(sessionId: String, ownerId: String)
}

internal interface NativeVideoOutputSource {
    fun current(): NativeVideoOutputHost?
    fun observe(ownerId: String, onChanged: () -> Unit)
    fun removeObserver(ownerId: String)
}

internal class NativeVideoPlatformViewFactory(
    private val source: NativeVideoOutputSource
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    companion object {
        const val viewType = "com.doujin.audio/native_video_surface"
    }

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val sessionId = (args as? Map<*, *>)
            ?.get("sessionId")
            ?.toString()
            ?.trim()
            .orEmpty()
        return NativeVideoPlatformView(context, viewId, sessionId, source)
    }
}

private class VideoSurfaceContainer(
    context: Context,
    private val onVisibilityChanged: (defer: Boolean) -> Unit
) : FrameLayout(context) {
    val isWindowVisible: Boolean
        get() = isAttachedToWindow && windowVisibility == View.VISIBLE

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        onVisibilityChanged(false)
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        onVisibilityChanged(true)
    }

    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        onVisibilityChanged(visibility != View.VISIBLE)
    }
}

private class NativeVideoPlatformView(
    context: Context,
    viewId: Int,
    private val sessionId: String,
    private val source: NativeVideoOutputSource
) : PlatformView, NativeVideoOutputBinding<Player> {
    private val ownerId = "native-video-$viewId-${System.identityHashCode(this)}"
    private var boundHost: NativeVideoOutputHost? = null
    private var disposed = false
    private val mainHandler = Handler(Looper.getMainLooper())
    private val refreshVisibility = Runnable {
        if (!disposed) boundHost?.refresh(sessionId, ownerId)
    }
    private val playerView = LayoutInflater.from(context)
        .inflate(R.layout.native_video_player_view, null, false) as PlayerView
    private val container = VideoSurfaceContainer(context, ::handleViewVisibilityChanged).apply {
        addView(
            playerView,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            )
        )
    }
    override val isViewVisible: Boolean
        get() = !disposed && container.isWindowVisible

    init {
        if (sessionId.isNotEmpty()) {
            source.observe(ownerId) {
                // A delayed view callback must not reconnect a retired service.
                container.post { if (!disposed) connect(source.current()) }
            }
            connect(source.current())
        }
    }

    override fun getView(): View = container

    override fun dispose() {
        if (disposed) return
        disposed = true
        mainHandler.removeCallbacks(refreshVisibility)
        source.removeObserver(ownerId)
        boundHost?.detach(sessionId, ownerId)
        boundHost = null
        setKeepScreenOn(false)
        bindPlayer(null)
    }

    override fun bindPlayer(player: Player?) {
        if (playerView.player !== player) playerView.player = player
    }

    override fun setKeepScreenOn(keepScreenOn: Boolean) {
        playerView.keepScreenOn = keepScreenOn
    }

    private fun connect(host: NativeVideoOutputHost?) {
        if (disposed || boundHost === host) return
        boundHost?.detach(sessionId, ownerId)
        boundHost = host
        if (host == null) {
            setKeepScreenOn(false)
            bindPlayer(null)
            return
        }
        host.attach(sessionId, ownerId, this) {
            container.post {
                if (!disposed && boundHost === host) {
                    host.refresh(sessionId, ownerId)
                }
            }
        }
    }

    private fun handleViewVisibilityChanged(defer: Boolean) {
        if (disposed) return
        mainHandler.removeCallbacks(refreshVisibility)
        if (defer) {
            // A same-turn reattach can keep the current PlayerView binding.
            mainHandler.post(refreshVisibility)
        } else {
            refreshVisibility.run()
        }
    }
}
