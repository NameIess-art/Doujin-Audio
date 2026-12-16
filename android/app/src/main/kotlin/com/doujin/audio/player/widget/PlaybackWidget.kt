package com.doujin.audio.player.widget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Shader
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.Log
import android.view.View
import android.widget.RemoteViews
import com.doujin.audio.player.notification.PlaybackDetailIntent
import com.doujin.audio.R
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_NEXT
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_PAUSE
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_PLAY
import com.doujin.audio.player.service.NATIVE_PLAYBACK_TRANSPORT_PREVIOUS
import java.lang.ref.WeakReference
import java.util.UUID
import java.util.concurrent.Executors

internal data class PlaybackWidgetState(
    val sessionId: String,
    val title: String?,
    val subtitle: String?,
    val artwork: Bitmap?,
    val playing: Boolean,
    val previous: Boolean,
    val next: Boolean,
    val path: String? = null,
    val coverColors: Map<String, Int>? = null,
    val workSubtitle: String? = null
) {
    val toggle get() = if (playing) NATIVE_PLAYBACK_TRANSPORT_PAUSE else NATIVE_PLAYBACK_TRANSPORT_PLAY
    val displaySubtitle: String?
        get() = subtitle?.takeIf(String::isNotBlank) ?: workSubtitle?.takeIf(String::isNotBlank)

    fun accepts(command: String) = when (command) {
        NATIVE_PLAYBACK_TRANSPORT_PREVIOUS -> previous
        NATIVE_PLAYBACK_TRANSPORT_NEXT -> next
        else -> command == toggle
    }
}

internal interface PlaybackWidgetController {
    val widgetState: PlaybackWidgetState?
    fun syncWidgetForDesktop()
    fun syncSubtitleTarget()
    fun handleWidgetTransport(command: String, sessionId: String)
}

class StandardPlaybackWidget : PlaybackWidget(R.layout.widget_standard)
class CompactPlaybackWidget : PlaybackWidget(R.layout.widget_compact)
class SquarePlaybackWidget : PlaybackWidget(R.layout.widget_square)

abstract class PlaybackWidget(private val layout: Int) : AppWidgetProvider() {
    override fun onDisabled(context: Context) {
        controller()?.syncSubtitleTarget()
    }

    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val playback = controller()
        playback?.syncWidgetForDesktop()
        playback?.syncSubtitleTarget()
        val state = playback?.widgetState
        for (id in ids) update(context, manager, id, manager.getAppWidgetOptions(id), state)
    }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) {
        update(context, manager, id, options, controller()?.widgetState)
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != CONTROL) {
            super.onReceive(context, intent)
            return
        }
        val playback = controller()
        val state = playback?.widgetState
        val data = intent.data
        val command = data?.lastPathSegment
        // A launcher can keep an old RemoteViews after the playback process was killed.
        if (state != null && data?.authority == processId && data.pathSegments.firstOrNull() == state.sessionId &&
            command != null && state.accepts(command)
        ) {
            playback.handleWidgetTransport(command, state.sessionId)
        } else {
            refresh(context, state)
        }
    }

    private fun update(context: Context, manager: AppWidgetManager, id: Int, options: Bundle, state: PlaybackWidgetState?) {
        val height = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT)
        val views = render(context, state, height)
        manager.updateAppWidget(id, views)
    }

    internal fun render(context: Context, state: PlaybackWidgetState?, height: Int): RemoteViews {
        val views = RemoteViews(context.packageName, layout)
        PlaybackWidgetTheme.apply(context, views, state?.coverColors)
        views.setOnClickPendingIntent(R.id.widget_root, PlaybackDetailIntent.create(context, state?.sessionId))
        val compact = layout == R.layout.widget_compact
        val subtitle = if (state == null) context.getString(R.string.widget_open) else state.displaySubtitle
        val title = state?.title?.takeIf { it.isNotBlank() } ?: context.getString(R.string.app_name)
        views.setTextViewText(R.id.widget_title, title)
        if (compact) {
            val scale = context.resources.configuration.fontScale
            val bothFit = (height.takeIf { it > 0 } ?: 48) >= 10 + 36 * scale
            views.setViewVisibility(R.id.widget_title, if (state != null || bothFit) View.VISIBLE else View.GONE)
            views.setViewVisibility(R.id.widget_subtitle_slot, if (state == null || bothFit) View.VISIBLE else View.GONE)
        }
        views.bindSubtitle(subtitle)
        val art = state?.artwork
        val cornerRatio = when (layout) {
            R.layout.widget_compact -> 0.30f
            R.layout.widget_square -> 0.16f
            else -> 0.12f
        }
        if (art != null && !art.isRecycled) {
            views.setImageViewBitmap(R.id.widget_art, roundedCover(art, if (compact) 192 else 384, cornerRatio))
            views.setViewVisibility(R.id.widget_art, View.VISIBLE)
            views.setViewVisibility(R.id.widget_art_placeholder, View.GONE)
        } else {
            views.setViewVisibility(R.id.widget_art, View.GONE)
            views.setViewVisibility(R.id.widget_art_placeholder, View.VISIBLE)
        }
        views.setViewVisibility(R.id.widget_controls, if (state == null) View.GONE else View.VISIBLE)
        if (state == null) return views
        bindControls(context, views, state)
        return views
    }

    internal fun renderControlsOnly(context: Context, state: PlaybackWidgetState): RemoteViews {
        val views = RemoteViews(context.packageName, layout)
        bindControls(context, views, state)
        return views
    }

    private fun bindControls(context: Context, views: RemoteViews, state: PlaybackWidgetState) {
        fun bind(id: Int, command: String) {
            val enabled = state.accepts(command)
            views.setBoolean(id, "setEnabled", enabled)
            views.setInt(id, "setImageAlpha", if (enabled) 255 else 97)
            val intent = Intent(context, javaClass).apply {
                action = CONTROL
                data = Uri.Builder().scheme("doujin-widget").authority(processId)
                    .appendPath(state.sessionId).appendPath(command).build()
            }
            views.setOnClickPendingIntent(id, if (enabled) PendingIntent.getBroadcast(context, 0, intent, FLAGS) else null)
        }
        views.setImageViewResource(R.id.widget_toggle,
            if (state.playing) R.drawable.ic_notification_pause else R.drawable.ic_notification_play)
        views.setContentDescription(R.id.widget_toggle, context.getString(
            if (state.playing) R.string.playback_action_pause else R.string.playback_action_play))
        bind(R.id.widget_previous, NATIVE_PLAYBACK_TRANSPORT_PREVIOUS)
        bind(R.id.widget_toggle, state.toggle)
        bind(R.id.widget_next, NATIVE_PLAYBACK_TRANSPORT_NEXT)
    }

    internal companion object {
        // The launcher can instantiate this receiver before any playback service has started.
        @Volatile
        var controller: () -> PlaybackWidgetController? = { null }

        private data class RoundedCoverKey(
            val sourceIdentity: Int,
            val sourceWidth: Int,
            val sourceHeight: Int,
            val limit: Int,
            val cornerRatioBits: Int
        )

        private data class CachedRoundedCover(
            val source: WeakReference<Bitmap>,
            val rounded: Bitmap
        )

        private const val MAX_ROUNDED_COVER_CACHE = 6
        private val roundedCoverCache = object : LinkedHashMap<RoundedCoverKey, CachedRoundedCover>(8, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<RoundedCoverKey, CachedRoundedCover>?): Boolean =
                size > MAX_ROUNDED_COVER_CACHE
        }

        private fun RemoteViews.bindSubtitle(text: String?) {
            setTextViewText(R.id.widget_subtitle, text)
            setViewVisibility(R.id.widget_subtitle, if (text.isNullOrBlank()) View.GONE else View.VISIBLE)
        }

        internal fun roundedCover(source: Bitmap, limit: Int, cornerRatio: Float = 1f / 6f): Bitmap {
            val cacheKey = RoundedCoverKey(
                sourceIdentity = System.identityHashCode(source),
                sourceWidth = source.width,
                sourceHeight = source.height,
                limit = limit,
                cornerRatioBits = cornerRatio.toBits()
            )
            synchronized(roundedCoverCache) {
                val cached = roundedCoverCache[cacheKey]
                if (cached != null) {
                    val cachedSource = cached.source.get()
                    if (cachedSource === source && !cachedSource.isRecycled && !cached.rounded.isRecycled) {
                        return cached.rounded
                    }
                    roundedCoverCache.remove(cacheKey)
                }
            }
            val unit = minOf(source.width / 4, source.height / 3, limit / 4).coerceAtLeast(1)
            val width = unit * 4f
            val height = unit * 3f
            val radius = (height * cornerRatio).coerceIn(0f, height / 2f)
            val scale = maxOf(width / source.width, height / source.height)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG).apply {
                shader = BitmapShader(source, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP).apply {
                    setLocalMatrix(Matrix().apply {
                        setScale(scale, scale)
                        postTranslate((width - source.width * scale) / 2, (height - source.height * scale) / 2)
                    })
                }
            }
            val result = Bitmap.createBitmap(unit * 4, unit * 3, Bitmap.Config.ARGB_8888).also {
                Canvas(it).drawRoundRect(0f, 0f, width, height, radius, radius, paint)
            }
            synchronized(roundedCoverCache) {
                roundedCoverCache[cacheKey] = CachedRoundedCover(WeakReference(source), result)
            }
            return result
        }

        private const val CONTROL = "com.doujin.audio.widget.CONTROL"
        private const val FLAGS = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        private val processId = UUID.randomUUID().toString()
        private val providers by lazy { listOf(StandardPlaybackWidget(), CompactPlaybackWidget(), SquarePlaybackWidget()) }

        private data class PendingRefresh(
            val context: Context,
            val state: PlaybackWidgetState?,
            val subtitleOnly: Boolean,
            val controlsOnly: Boolean
        )

        private val refreshLock = Any()
        private var pendingRefresh: PendingRefresh? = null
        private var refreshScheduled = false
        private val refreshExecutor = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "playback-widget-refresh").apply { isDaemon = true }
        }

        fun hasInstances(context: Context): Boolean = try {
            val manager = AppWidgetManager.getInstance(context)
            manager != null && providers.any { manager.getAppWidgetIds(ComponentName(context, it.javaClass)).isNotEmpty() }
        } catch (error: RuntimeException) {
            Log.w("PlaybackWidget", "Unable to query installed widgets", error)
            false
        }

        fun refresh(
            context: Context,
            state: PlaybackWidgetState?,
            subtitleOnly: Boolean = false,
            controlsOnly: Boolean = false
        ) {
            val appContext = context.applicationContext ?: context
            if (Build.FINGERPRINT == "robolectric") {
                applyRefresh(appContext, state, subtitleOnly, controlsOnly)
                return
            }
            val shouldSubmit: Boolean
            synchronized(refreshLock) {
                val previous = pendingRefresh
                val mergedSubtitleOnly = subtitleOnly && (previous == null || previous.subtitleOnly)
                val mergedControlsOnly = controlsOnly && (previous == null || previous.controlsOnly)
                pendingRefresh = PendingRefresh(
                    context = appContext,
                    state = state,
                    subtitleOnly = mergedSubtitleOnly,
                    controlsOnly = mergedControlsOnly
                )
                shouldSubmit = !refreshScheduled
                refreshScheduled = true
            }
            if (shouldSubmit) {
                refreshExecutor.execute(::drainPendingRefreshes)
            }
        }

        private fun drainPendingRefreshes() {
            while (true) {
                val next = synchronized(refreshLock) {
                    val pending = pendingRefresh
                    pendingRefresh = null
                    if (pending == null) {
                        refreshScheduled = false
                    }
                    pending
                } ?: return
                applyRefresh(next.context, next.state, next.subtitleOnly, next.controlsOnly)
            }
        }

        private fun applyRefresh(
            context: Context,
            state: PlaybackWidgetState?,
            subtitleOnly: Boolean,
            controlsOnly: Boolean
        ) {
            val manager = AppWidgetManager.getInstance(context) ?: return
            for (provider in providers) {
                try {
                    val ids = manager.getAppWidgetIds(ComponentName(context, provider.javaClass))
                    if (ids.isEmpty()) continue
                    if (subtitleOnly) {
                        val partial = RemoteViews(context.packageName, provider.layout)
                        partial.bindSubtitle(state?.displaySubtitle)
                        manager.partiallyUpdateAppWidget(ids, partial)
                    } else if (controlsOnly && state != null) {
                        manager.partiallyUpdateAppWidget(ids, provider.renderControlsOnly(context, state))
                    } else {
                        for (id in ids) provider.update(context, manager, id, manager.getAppWidgetOptions(id), state)
                    }
                } catch (error: RuntimeException) {
                    // A launcher or binder failure must never roll back foreground playback.
                    Log.w("PlaybackWidget", "Unable to update ${provider.javaClass.simpleName}", error)
                }
            }
        }
    }
}
