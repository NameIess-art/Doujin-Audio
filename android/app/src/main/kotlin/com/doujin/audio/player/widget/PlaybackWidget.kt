package com.doujin.audio.player.widget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Shader
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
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
    override fun onEnabled(context: Context) {
        super.onEnabled(context)
        setHasInstances(context, true)
    }

    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        super.onDeleted(context, appWidgetIds)
        invalidateInstancesCache(context, syncController = true)
    }

    override fun onDisabled(context: Context) {
        super.onDisabled(context)
        invalidateInstancesCache(context, syncController = true)
        controller()?.syncSubtitleTarget()
    }

    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        if (ids.isNotEmpty()) setHasInstances(context, true)
        val playback = controller()
        playback?.syncWidgetForDesktop()
        playback?.syncSubtitleTarget()
        val state = playback?.widgetState
        if (ids.isEmpty()) return
        if (Build.FINGERPRINT == "robolectric") {
            for (id in ids) update(context, manager, id, manager.getAppWidgetOptions(id), state)
            return
        }
        val appContext = context.applicationContext ?: context
        val idsCopy = ids.copyOf()
        val pendingResult = goAsync()
        refreshExecutor.execute {
            try {
                for (id in idsCopy) update(appContext, manager, id, manager.getAppWidgetOptions(id), state)
            } catch (error: RuntimeException) {
                Log.w("PlaybackWidget", "Unable to update ${javaClass.simpleName}", error)
            } finally {
                pendingResult?.finish()
            }
        }
    }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) {
        setHasInstances(context, true)
        val state = controller()?.widgetState
        if (Build.FINGERPRINT == "robolectric") {
            update(context, manager, id, options, state)
            return
        }
        val appContext = context.applicationContext ?: context
        val optionsCopy = Bundle(options)
        val pendingResult = goAsync()
        refreshExecutor.execute {
            try {
                update(appContext, manager, id, optionsCopy, state)
            } catch (error: RuntimeException) {
                Log.w("PlaybackWidget", "Unable to update ${javaClass.simpleName}", error)
            } finally {
                pendingResult?.finish()
            }
        }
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
        val (width, height) = resolveWidgetSize(context, options)
        val views = render(context, state, height, width)
        manager.updateAppWidget(id, views)
    }

    internal fun render(
        context: Context,
        state: PlaybackWidgetState?,
        height: Int,
        width: Int = 0
    ): RemoteViews {
        val views = RemoteViews(context.packageName, layout)
        val art = state?.artwork?.takeUnless { it.isRecycled }
        PlaybackWidgetTheme.apply(context, views, state?.coverColors, hasArtwork = art != null)
        views.setOnClickPendingIntent(R.id.widget_root, PlaybackDetailIntent.create(context, state?.sessionId))
        val compact = layout == R.layout.widget_compact
        val square = layout == R.layout.widget_square
        val subtitle = if (state == null) context.getString(R.string.widget_open) else state.displaySubtitle
        val title = state?.title?.takeIf { it.isNotBlank() } ?: context.getString(R.string.app_name)
        views.setTextViewText(R.id.widget_title, title)
        var squareIconFits = true
        if (compact) {
            val scale = context.resources.configuration.fontScale
            val bothFit = (height.takeIf { it > 0 } ?: 48) >= 10 + 36 * scale
            views.setViewVisibility(R.id.widget_title, if (state != null || bothFit) View.VISIBLE else View.GONE)
            views.setViewVisibility(R.id.widget_subtitle_slot, if (state == null || bothFit) View.VISIBLE else View.GONE)
        } else if (square) {
            val scale = context.resources.configuration.fontScale
            val effectiveHeight = height.takeIf { it > 0 } ?: 110
            val controlsHeight = if (state == null) 0f else 40f
            val subtitleFits = state == null || effectiveHeight >= 16f + controlsHeight + 42f * scale
            squareIconFits = effectiveHeight >= 16f + controlsHeight + (if (subtitleFits) 36f else 20f) * scale + 18f
            views.setViewVisibility(R.id.widget_subtitle_slot, if (subtitleFits) View.VISIBLE else View.GONE)
        }
        views.bindSubtitle(subtitle)
        views.setViewVisibility(R.id.widget_scrim, if (art != null) View.VISIBLE else View.GONE)
        val placeholder = if (art == null) View.VISIBLE else View.GONE
        views.setViewVisibility(R.id.widget_art_placeholder, placeholder)
        views.setViewVisibility(
            R.id.widget_art_placeholder_icon,
            when {
                square && !squareIconFits -> View.GONE
                art == null -> View.VISIBLE
                else -> View.INVISIBLE
            }
        )
        if (art != null) {
            val cover = if (Build.VERSION.SDK_INT >= 31) art else {
                // Before Android 12, RemoteViews cannot clip children to the card outline.
                val w = width.takeIf { it > 0 } ?: if (layout == R.layout.widget_square) 110 else 250
                val h = height.takeIf { it > 0 } ?: if (compact) 48 else 110
                val density = context.resources.displayMetrics.density
                val scale = minOf(density, 512f / maxOf(w, h))
                croppedCover(
                    art,
                    (w * scale).toInt().coerceAtLeast(1),
                    (h * scale).toInt().coerceAtLeast(1),
                    context.resources.getDimension(R.dimen.widget_card_radius) / density / h
                )
            }
            views.setImageViewBitmap(R.id.widget_art, cover)
            views.setViewVisibility(R.id.widget_art, View.VISIBLE)
        } else {
            views.setViewVisibility(R.id.widget_art, View.GONE)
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
            val outputWidth: Int,
            val outputHeight: Int,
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

        internal fun resolveWidgetSize(context: Context, options: Bundle): Pair<Int, Int> {
            val minWidth = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH)
            val maxWidth = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH)
            val minHeight = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT)
            val maxHeight = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT)
            val isLandscape = context.resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
            val width = if (isLandscape) {
                maxWidth.takeIf { it > 0 } ?: minWidth
            } else {
                minWidth.takeIf { it > 0 } ?: maxWidth
            }
            val height = if (isLandscape) {
                minHeight.takeIf { it > 0 } ?: maxHeight
            } else {
                maxHeight.takeIf { it > 0 } ?: minHeight
            }
            return width to height
        }

        private fun RemoteViews.bindSubtitle(text: String?) {
            setTextViewText(R.id.widget_subtitle, text)
            setViewVisibility(R.id.widget_subtitle, if (text.isNullOrBlank()) View.GONE else View.VISIBLE)
        }

        private fun croppedCover(source: Bitmap, widthPx: Int, heightPx: Int, cornerRatio: Float): Bitmap {
            val cacheKey = RoundedCoverKey(
                sourceIdentity = System.identityHashCode(source),
                sourceWidth = source.width,
                sourceHeight = source.height,
                outputWidth = widthPx,
                outputHeight = heightPx,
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
            val width = widthPx.toFloat()
            val height = heightPx.toFloat()
            val radius = (height * cornerRatio).coerceIn(0f, minOf(width, height) / 2f)
            val scale = maxOf(width / source.width, height / source.height)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG).apply {
                shader = BitmapShader(source, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP).apply {
                    setLocalMatrix(Matrix().apply {
                        setScale(scale, scale)
                        postTranslate((width - source.width * scale) / 2, (height - source.height * scale) / 2)
                    })
                }
            }
            val result = Bitmap.createBitmap(widthPx, heightPx, Bitmap.Config.ARGB_8888).also {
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

        private data class CachedInstances(
            val owner: Context,
            val hasAny: Boolean
        )

        private val mainHandler by lazy { Handler(Looper.getMainLooper()) }
        private val refreshLock = Any()
        private var pendingRefresh: PendingRefresh? = null
        private var refreshScheduled = false
        private val instancesLock = Any()
        @Volatile
        private var cachedInstances: CachedInstances? = null
        private var instancesRefreshScheduled = false
        private val refreshExecutor = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "playback-widget-refresh").apply { isDaemon = true }
        }

        internal fun executeOffMain(task: () -> Unit) {
            refreshExecutor.execute {
                try {
                    task()
                } catch (error: RuntimeException) {
                    Log.w("PlaybackWidget", "Background widget task failed", error)
                }
            }
        }

        internal fun setHasInstances(context: Context, hasAny: Boolean) {
            val appContext = context.applicationContext ?: context
            cachedInstances = CachedInstances(appContext, hasAny)
        }

        internal fun invalidateInstancesCache(context: Context, syncController: Boolean = false) {
            val appContext = context.applicationContext ?: context
            synchronized(instancesLock) {
                if (cachedInstances?.owner === appContext) {
                    cachedInstances = null
                }
            }
            if (Build.FINGERPRINT != "robolectric") {
                scheduleInstancesRefresh(appContext, syncController = syncController)
            }
        }

        private fun queryHasInstancesSync(appContext: Context): Boolean = try {
            val manager = AppWidgetManager.getInstance(appContext)
            manager != null && providers.any {
                manager.getAppWidgetIds(ComponentName(appContext, it.javaClass)).isNotEmpty()
            }
        } catch (error: RuntimeException) {
            Log.w("PlaybackWidget", "Unable to query installed widgets", error)
            false
        }

        private fun scheduleInstancesRefresh(appContext: Context, syncController: Boolean) {
            val shouldSubmit = synchronized(instancesLock) {
                if (instancesRefreshScheduled) false
                else {
                    instancesRefreshScheduled = true
                    true
                }
            }
            if (!shouldSubmit) return
            refreshExecutor.execute {
                val previous = cachedInstances?.takeIf { it.owner === appContext }?.hasAny
                val detected = queryHasInstancesSync(appContext)
                synchronized(instancesLock) {
                    cachedInstances = CachedInstances(appContext, detected)
                    instancesRefreshScheduled = false
                }
                if (syncController || (detected && previous != true)) {
                    mainHandler.post {
                        controller()?.let { playback ->
                            if (detected) playback.syncWidgetForDesktop()
                            playback.syncSubtitleTarget()
                        }
                    }
                }
            }
        }

        fun hasInstances(context: Context): Boolean {
            val appContext = context.applicationContext ?: context
            val cached = cachedInstances
            if (cached != null && cached.owner === appContext) {
                // In Robolectric tests, ShadowAppWidgetManager.createWidget can register
                // a widget without invoking onEnabled/onUpdate; keep tests deterministic
                // while caching all production lookups cleanly in memory.
                if (Build.FINGERPRINT != "robolectric") return cached.hasAny
            }
            if (Build.FINGERPRINT != "robolectric" && Looper.myLooper() == Looper.getMainLooper()) {
                scheduleInstancesRefresh(appContext, syncController = false)
                return false
            }
            return queryHasInstancesSync(appContext).also {
                cachedInstances = CachedInstances(appContext, it)
            }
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
            val knownInstances = cachedInstances?.takeIf { it.owner === appContext }
            if (knownInstances != null && !knownInstances.hasAny) {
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

        @Volatile
        private var lastAppliedSubtitleVisible: Boolean? = null

        private fun applyRefresh(
            context: Context,
            state: PlaybackWidgetState?,
            subtitleOnly: Boolean,
            controlsOnly: Boolean
        ) {
            val manager = AppWidgetManager.getInstance(context) ?: return
            var anyPresent = false
            var querySucceeded = true
            val subtitleVisible = if (state == null) true else !state.displaySubtitle.isNullOrBlank()
            val subtitleVisibilityChanged = lastAppliedSubtitleVisible != subtitleVisible
            for (provider in providers) {
                try {
                    val ids = manager.getAppWidgetIds(ComponentName(context, provider.javaClass))
                    if (ids.isEmpty()) continue
                    anyPresent = true
                    val squareNeedsFullCoverRelayout =
                        provider is SquarePlaybackWidget && subtitleVisibilityChanged && state?.artwork != null
                    if (subtitleOnly && !squareNeedsFullCoverRelayout) {
                        val partial = RemoteViews(context.packageName, provider.layout)
                        partial.bindSubtitle(state?.displaySubtitle)
                        manager.partiallyUpdateAppWidget(ids, partial)
                    } else if (controlsOnly && state != null) {
                        manager.partiallyUpdateAppWidget(ids, provider.renderControlsOnly(context, state))
                    } else {
                        for (id in ids) provider.update(context, manager, id, manager.getAppWidgetOptions(id), state)
                    }
                } catch (error: RuntimeException) {
                    querySucceeded = false
                    // A launcher or binder failure must never roll back foreground playback.
                    Log.w("PlaybackWidget", "Unable to update ${provider.javaClass.simpleName}", error)
                }
            }
            if (querySucceeded) {
                lastAppliedSubtitleVisible = subtitleVisible
            }
            if (querySucceeded || anyPresent) {
                val previous = cachedInstances?.takeIf { it.owner === context }?.hasAny
                cachedInstances = CachedInstances(context, anyPresent)
                if (Build.FINGERPRINT != "robolectric" && anyPresent && previous != true) {
                    mainHandler.post {
                        controller()?.let { playback ->
                            playback.syncWidgetForDesktop()
                            playback.syncSubtitleTarget()
                        }
                    }
                }
            }
        }
    }
}
