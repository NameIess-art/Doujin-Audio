package com.doujin.audio.subtitle

import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Binder
import android.os.Build
import android.os.IBinder
import android.text.Layout
import android.text.Spannable
import android.text.SpannableStringBuilder
import android.text.TextDirectionHeuristics
import android.text.TextPaint
import android.text.TextUtils
import android.text.style.AlignmentSpan
import android.text.style.ForegroundColorSpan
import android.text.style.LeadingMarginSpan
import android.text.style.LineHeightSpan
import android.text.style.RelativeSizeSpan
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowInsets
import android.view.WindowManager
import android.view.animation.DecelerateInterpolator
import android.widget.TextView
import androidx.core.graphics.ColorUtils
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.roundToInt

private const val INITIAL_WIDTH_DP = 160f
private const val SOURCE_SIZE_RATIO = 0.72f
private const val GROUP_SPACING_DP = 8f
private const val OVERLAY_POS_PREFS = "subtitle_overlay_position"
private const val KEY_OVERLAY_X = "x"
private const val KEY_OVERLAY_Y = "y"

// Match appReadableOnColor, including the black fallback between the two AA cutoffs.
private fun subtitleBorderColor(background: Int): Int {
    val ink = Color.rgb(24, 25, 29)
    val luminance = ColorUtils.calculateLuminance(background)
    val color = when {
        luminance + 0.05 >= 4.5 * (ColorUtils.calculateLuminance(ink) + 0.05) -> ink
        1.05 / (luminance + 0.05) >= 4.5 -> Color.WHITE
        else -> Color.BLACK
    }
    return ColorUtils.setAlphaComponent(color, 64)
}

class SubtitleOverlayService : Service() {

    private lateinit var windowManager: WindowManager
    private var subtitleTextView: TextView? = null
    private lateinit var params: WindowManager.LayoutParams
    private val binder = LocalBinder()
    private var appliedStyle: OverlayStyle? = null
    private var appliedContent: List<SubtitleOverlayEntry>? = null
    private var currentCornerRadiusPx: Float = 0f
    private var snapAnimator: ValueAnimator? = null
    private var dragSafeArea: DisplaySafeArea? = null
    private var dragLayoutUpdatePending = false
    private var lastAppliedDensityDpi: Int? = null
    private var lastAppliedFontScale: Float? = null
    private val applyPendingDragLayout = Runnable {
        dragLayoutUpdatePending = false
        val view = subtitleTextView ?: return@Runnable
        updateOverlayLayout(view)
    }

    private data class OverlayStyle(
        val fontSize: Float,
        val backgroundColor: String,
        val textColor: String,
        val fontFamily: String,
        val borderDepth: Float
    )

    private fun dp(value: Float): Float = value * resources.displayMetrics.density

    private fun dpInt(value: Float): Int = dp(value).roundToInt()

    inner class LocalBinder : Binder() {
        fun getService(): SubtitleOverlayService = this@SubtitleOverlayService
    }

    override fun onBind(intent: Intent?): IBinder {
        return binder
    }

    override fun onUnbind(intent: Intent?): Boolean {
        removeOverlayView()
        return false
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        super.onTaskRemoved(rootIntent)
        removeOverlayView()
        stopSelf()
    }

    override fun onCreate() {
        super.onCreate()
        windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        createOverlay()
    }

    private data class DisplaySafeArea(
        val width: Int,
        val height: Int,
        val insetLeft: Int,
        val insetTop: Int,
        val insetRight: Int,
        val insetBottom: Int
    )

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        val densityChanged = lastAppliedDensityDpi != null &&
            lastAppliedDensityDpi != newConfig.densityDpi
        val fontScaleChanged = lastAppliedFontScale != null &&
            lastAppliedFontScale != newConfig.fontScale
        val savedStyle = appliedStyle
        if (densityChanged || fontScaleChanged) appliedStyle = null
        dragSafeArea = null
        val view = subtitleTextView ?: return
        val area = displaySafeArea()
        view.maxWidth = maxOverlayWidthPx(area)
        appliedContent?.let { renderContent(view, it, area) }
        val (measuredW, measuredH) = measureOverlaySize(view, area)
        clampParamsToDisplayBounds(view, measuredW, measuredH, area)
        updateOverlayLayout(view)
        if ((densityChanged || fontScaleChanged) && savedStyle != null) {
            setStyle(savedStyle.fontSize, savedStyle.backgroundColor, savedStyle.textColor,
                savedStyle.fontFamily, savedStyle.borderDepth)
        }
    }

    private fun systemBarDimensionPx(name: String): Int {
        val id = resources.getIdentifier(name, "dimen", "android")
        return if (id > 0) resources.getDimensionPixelSize(id) else 0
    }

    private fun displaySafeArea(): DisplaySafeArea {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val metrics = windowManager.currentWindowMetrics
            val bounds = metrics.bounds
            if (bounds.width() > 0 && bounds.height() > 0) {
                val insets = metrics.windowInsets.getInsetsIgnoringVisibility(
                    WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout()
                )
                return DisplaySafeArea(
                    width = bounds.width(),
                    height = bounds.height(),
                    insetLeft = insets.left,
                    insetTop = insets.top,
                    insetRight = insets.right,
                    insetBottom = insets.bottom
                )
            }
        }
        val dm = resources.displayMetrics
        val statusBarHeight = systemBarDimensionPx("status_bar_height")
        val navBarHeight = systemBarDimensionPx("navigation_bar_height")
        val isLandscape = resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
        val insetSide = if (isLandscape) navBarHeight else 0
        return DisplaySafeArea(
            width = dm.widthPixels,
            height = dm.heightPixels,
            insetLeft = insetSide,
            insetTop = statusBarHeight,
            insetRight = insetSide,
            insetBottom = if (isLandscape) 0 else navBarHeight
        )
    }

    private fun maxOverlayWidthPx(area: DisplaySafeArea = displaySafeArea()): Int {
        val usableWidth = (area.width - area.insetLeft - area.insetRight).coerceAtLeast(0)
        return (usableWidth - dpInt(32f)).coerceAtLeast(dpInt(160f))
    }

    private fun measureOverlaySize(
        view: TextView,
        area: DisplaySafeArea = displaySafeArea()
    ): Pair<Int, Int> {
        val maxW = maxOverlayWidthPx(area)
        val widthSpec = if (params.width > 0) {
            View.MeasureSpec.makeMeasureSpec(minOf(params.width, maxW), View.MeasureSpec.EXACTLY)
        } else {
            View.MeasureSpec.makeMeasureSpec(maxW, View.MeasureSpec.AT_MOST)
        }
        val heightSpec = if (params.height > 0) {
            View.MeasureSpec.makeMeasureSpec(params.height, View.MeasureSpec.EXACTLY)
        } else {
            View.MeasureSpec.makeMeasureSpec(area.height.coerceAtLeast(1), View.MeasureSpec.AT_MOST)
        }
        view.measure(widthSpec, heightSpec)
        return view.measuredWidth to view.measuredHeight
    }

    private fun clampParamsToDisplayBounds(
        view: View,
        measuredW: Int = 0,
        measuredH: Int = 0,
        area: DisplaySafeArea = displaySafeArea()
    ) {
        val viewW = measuredW.takeIf { it > 0 } ?: view.width.takeIf { it > 0 } ?: dpInt(INITIAL_WIDTH_DP)
        val viewH = measuredH.takeIf { it > 0 } ?: view.height.takeIf { it > 0 } ?: dpInt(48f)
        val marginX = dpInt(12f)
        val minX = area.insetLeft + marginX - (area.width - viewW) / 2
        val maxX = (area.width - viewW) / 2 - area.insetRight - marginX
        params.x = if (minX <= maxX) {
            params.x.coerceIn(minX, maxX)
        } else {
            (minX + maxX) / 2
        }
        val minY = maxOf(dpInt(24f), area.insetBottom + dpInt(12f))
        val topClearance = maxOf(dpInt(24f), area.insetTop + dpInt(12f))
        val maxY = (area.height - viewH - topClearance).coerceAtLeast(minY)
        params.y = params.y.coerceIn(minY, maxY)
    }

    private fun saveOverlayPosition() {
        getSharedPreferences(OVERLAY_POS_PREFS, MODE_PRIVATE)
            .edit()
            .putInt(KEY_OVERLAY_X, params.x)
            .putInt(KEY_OVERLAY_Y, params.y)
            .apply()
    }

    fun ensureOverlayAttached(): Boolean {
        if (subtitleTextView != null) return true
        return createOverlay()
    }

    @SuppressLint("ClickableViewAccessibility")
    private fun createOverlay(): Boolean {
        if (subtitleTextView != null) return true
        if (!canDrawSubtitleOverlays(this)) {
            stopSelf()
            return false
        }

        val layoutType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }

        params = WindowManager.LayoutParams(
            dpInt(INITIAL_WIDTH_DP),
            WindowManager.LayoutParams.WRAP_CONTENT,
            layoutType,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE,
            PixelFormat.TRANSLUCENT
        )

        val posPrefs = getSharedPreferences(OVERLAY_POS_PREFS, MODE_PRIVATE)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            params.layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
        params.alpha = 0f
        params.gravity = Gravity.CENTER_HORIZONTAL or Gravity.BOTTOM
        params.y = posPrefs.getInt(KEY_OVERLAY_Y, dpInt(100f))
        params.x = posPrefs.getInt(KEY_OVERLAY_X, 0)

        val initialArea = displaySafeArea()
        currentCornerRadiusPx = dp(16f * 0.9f)
        val textView = TextView(this).apply {
            minLines = 1
            maxWidth = maxOverlayWidthPx(initialArea)
            alpha = 0f
            fontFeatureSettings = "'tnum'"
            setTextColor(Color.WHITE)
            textSize = 16f
            setShadowLayer(dp(4f), 0f, dp(2f), Color.parseColor("#80000000"))
            setPadding(dpInt(22f), dpInt(12f), dpInt(22f), dpInt(12f))
            gravity = Gravity.CENTER
            textDirection = View.TEXT_DIRECTION_FIRST_STRONG_LTR
            includeFontPadding = false
            
            // Initial style (matches default borderDepth = 0.5 -> 2dp stroke)
            val shape = GradientDrawable().apply {
                cornerRadius = currentCornerRadiusPx
                setColor(Color.parseColor("#33000000"))
                setStroke(dpInt(2f), subtitleBorderColor(Color.BLACK))
            }
            background = shape
        }
        clampParamsToDisplayBounds(textView, area = initialArea)

        textView.setOnTouchListener(object : View.OnTouchListener {
            private var initialX = 0
            private var initialY = 0
            private var initialTouchX = 0f
            private var initialTouchY = 0f
            private var dragging = false

            override fun onTouch(v: View, event: MotionEvent): Boolean {
                when (event.action) {
                    MotionEvent.ACTION_DOWN -> {
                        snapAnimator?.cancel()
                        snapAnimator = null
                        initialX = params.x
                        initialY = params.y
                        initialTouchX = event.rawX
                        initialTouchY = event.rawY
                        dragging = false
                        dragSafeArea = displaySafeArea()
                        return true
                    }
                    MotionEvent.ACTION_MOVE -> {
                        val dx = event.rawX - initialTouchX
                        val dy = event.rawY - initialTouchY
                        if (!dragging) {
                            if (hypot(dx.toDouble(), dy.toDouble()) < ViewConfiguration.get(v.context).scaledTouchSlop) {
                                return true
                            }
                            dragging = true
                            v.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                            v.animate().scaleX(1.03f).scaleY(1.03f).setDuration(90L).start()
                        }
                        params.x = initialX + dx.toInt()
                        params.y = initialY - dy.toInt()
                        val safeArea = dragSafeArea ?: displaySafeArea().also { dragSafeArea = it }
                        clampParamsToDisplayBounds(v, area = safeArea)
                        if (subtitleTextView === textView && !dragLayoutUpdatePending) {
                            dragLayoutUpdatePending = true
                            textView.postOnAnimation(applyPendingDragLayout)
                        }
                        return true
                    }
                    MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                        dragSafeArea = null
                        if (dragLayoutUpdatePending) {
                            dragLayoutUpdatePending = false
                            textView.removeCallbacks(applyPendingDragLayout)
                            if (subtitleTextView === textView) {
                                updateOverlayLayout(textView)
                            }
                        }
                        if (dragging) {
                            dragging = false
                            v.animate().scaleX(1f).scaleY(1f).setDuration(140L).start()
                            if (abs(params.x) <= dpInt(24f) && params.x != 0) {
                                v.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                                val startX = params.x
                                snapAnimator = ValueAnimator.ofInt(startX, 0).apply {
                                    duration = 180L
                                    interpolator = DecelerateInterpolator()
                                    addUpdateListener { anim ->
                                        params.x = anim.animatedValue as Int
                                        if (subtitleTextView === textView) {
                                            updateOverlayLayout(textView)
                                        }
                                    }
                                    start()
                                }
                                params.x = 0
                            }
                            saveOverlayPosition()
                        }
                        return true
                    }
                }
                return false
            }
        })

        return try {
            windowManager.addView(textView, params)
            subtitleTextView = textView
            appliedStyle = OverlayStyle(16f, "#33000000", "#FFFFFFFF", "", 0.5f)
            lastAppliedDensityDpi = resources.configuration.densityDpi
            lastAppliedFontScale = resources.configuration.fontScale
            true
        } catch (_: WindowManager.BadTokenException) {
            stopSelf()
            false
        } catch (_: SecurityException) {
            stopSelf()
            false
        } catch (_: IllegalStateException) {
            stopSelf()
            false
        }
    }

    internal fun updateSubtitle(content: List<SubtitleOverlayEntry>) {
        val view = subtitleTextView ?: return
        view.post {
            if (subtitleTextView !== view || appliedContent == content) return@post
            val previous = appliedContent
            appliedContent = content
            val noCues = content.none { it.text.isNotBlank() }
            val keepBounds = noCues && (
                content.none { it.source != null } || previous?.map { it.source } == content.map { it.source }
            )
            val previousWidth = params.width
            val previousHeight = params.height
            val previousX = params.x
            val previousY = params.y
            val previousFlags = params.flags
            val previousAlpha = params.alpha
            // Android 12+ can block touches through an overlay even with a transparent drawable.
            val blank = noCues && content.none { !it.source.isNullOrBlank() }
            params.flags = if (blank) {
                params.flags or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
            } else {
                params.flags and WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE.inv()
            }
            params.alpha = if (blank) 0f else 1f
            if (blank) {
                view.animate().cancel()
                view.alpha = 0f
            } else if (previousAlpha == 0f || view.alpha < 1f) {
                view.animate().alpha(1f).setDuration(140L).start()
            }
            if (keepBounds) {
                // Subtitle gaps keep the previous cue's bounds.
                params.width = view.width.takeIf { it > 0 } ?: dpInt(INITIAL_WIDTH_DP)
                params.height = view.height.takeIf { it > 0 }
                    ?: WindowManager.LayoutParams.WRAP_CONTENT
            } else {
                params.width = WindowManager.LayoutParams.WRAP_CONTENT
                params.height = WindowManager.LayoutParams.WRAP_CONTENT
            }
            val area = displaySafeArea()
            renderContent(view, content, area)
            val (measuredW, measuredH) = measureOverlaySize(view, area)
            clampParamsToDisplayBounds(view, measuredW, measuredH, area)
            if (params.width != previousWidth ||
                params.height != previousHeight ||
                params.x != previousX ||
                params.y != previousY ||
                params.flags != previousFlags ||
                params.alpha != previousAlpha
            ) {
                updateOverlayLayout(view)
            }
        }
    }

    private fun renderContent(
        view: TextView,
        content: List<SubtitleOverlayEntry>,
        area: DisplaySafeArea = displaySafeArea()
    ) {
        val cleanedSources = Array<String?>(content.size) { index ->
            content[index].source?.trimEnd(' ', '\t', ':', '\uFF1A')?.takeIf { it.isNotEmpty() }
        }
        val hasAnySource = cleanedSources.any { it != null }
        if (!hasAnySource) {
            var singleText: String? = null
            var nonEmptyCount = 0
            for (entry in content) {
                if (entry.text.isEmpty()) continue
                nonEmptyCount++
                if (nonEmptyCount == 1) {
                    singleText = entry.text
                } else {
                    break
                }
            }
            if (nonEmptyCount == 0) {
                view.text = ""
                return
            }
            if (nonEmptyCount == 1) {
                view.text = singleText
                return
            }
            val spacingPx = dpInt(GROUP_SPACING_DP)
            view.text = SpannableStringBuilder().apply {
                for (entry in content) {
                    if (entry.text.isEmpty()) continue
                    if (isNotEmpty()) {
                        append('\n')
                        val start = length
                        append('\n')
                        setSpan(GroupSpacing(spacingPx), start, length, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                    }
                    append(entry.text)
                }
            }
            return
        }

        val labelPaint = TextPaint(view.paint).apply { textSize *= SOURCE_SIZE_RATIO }
        val maxViewWidth = maxOverlayWidthPx(area)
        val width = if (params.width > 0) minOf(params.width, maxViewWidth) else maxViewWidth
        val textWidth = (width - view.paddingLeft - view.paddingRight).coerceAtLeast(0).toFloat()
        val sourceInsetPx = if (currentCornerRadiusPx > view.paddingLeft) {
            ((currentCornerRadiusPx - view.paddingLeft) * 0.45f).roundToInt().coerceAtLeast(0)
        } else {
            0
        }
        val usableScreenWidth = (area.width - area.insetLeft - area.insetRight).coerceAtLeast(0)
        val screenCapWidth = (usableScreenWidth * 0.70f - view.paddingLeft - view.paddingRight).coerceAtLeast(0f)
        val maxBodyLineWidth = content.asSequence()
            .flatMap { it.text.lineSequence() }
            .filter { it.isNotEmpty() }
            .maxOfOrNull { line -> view.paint.measureText(line) }
            ?: 0f
        val rawSourceMaxWidth = if (maxBodyLineWidth > 0f) {
            maxOf(maxBodyLineWidth, dp(120f))
        } else {
            screenCapWidth
        }
        val sourceMaxWidth = (minOf(textWidth, screenCapWidth, rawSourceMaxWidth) - sourceInsetPx)
            .coerceAtLeast(0f)
        val sourceColor = run {
            val baseColor = view.currentTextColor
            val alpha = (Color.alpha(baseColor) * 0.75f).toInt().coerceIn(0, 255)
            Color.argb(alpha, Color.red(baseColor), Color.green(baseColor), Color.blue(baseColor))
        }
        val spacingPx = dpInt(GROUP_SPACING_DP)
        view.text = SpannableStringBuilder().apply {
            for (index in content.indices) {
                val text = content[index].text
                val cleanedSource = cleanedSources[index]
                val label = cleanedSource?.let {
                    TextUtils.ellipsize(it, labelPaint, sourceMaxWidth, TextUtils.TruncateAt.END)
                }
                val hasLabel = !label.isNullOrEmpty()
                if (!hasLabel && text.isEmpty()) continue
                if (isNotEmpty()) {
                    append('\n')
                    val start = length
                    append('\n')
                    setSpan(GroupSpacing(spacingPx), start, length, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
                if (label != null && hasLabel) {
                    val start = length
                    append(label)
                    val alignment = if (TextDirectionHeuristics.FIRSTSTRONG_LTR.isRtl(label, 0, label.length)) {
                        Layout.Alignment.ALIGN_OPPOSITE
                    } else {
                        Layout.Alignment.ALIGN_NORMAL
                    }
                    setSpan(AlignmentSpan.Standard(alignment), start, length, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                    if (sourceInsetPx > 0) {
                        setSpan(
                            LeadingMarginSpan.Standard(sourceInsetPx),
                            start,
                            length,
                            Spannable.SPAN_EXCLUSIVE_EXCLUSIVE
                        )
                    }
                    setSpan(RelativeSizeSpan(SOURCE_SIZE_RATIO), start, length, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                    setSpan(ForegroundColorSpan(sourceColor), start, length, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                    if (text.isNotEmpty()) append('\n')
                }
                append(text)
            }
        }
    }

    private class GroupSpacing(private val height: Int) : LineHeightSpan {
        override fun chooseHeight(
            text: CharSequence, start: Int, end: Int, spanstartv: Int, v: Int, metrics: Paint.FontMetricsInt
        ) {
            metrics.top = -height
            metrics.ascent = -height
            metrics.descent = 0
            metrics.bottom = 0
        }
    }

    private fun updateOverlayLayout(view: View) {
        try {
            windowManager.updateViewLayout(view, params)
        } catch (_: IllegalArgumentException) {
            // Overlay view was already detached concurrently.
        }
    }

    fun setStyle(
        fontSize: Float,
        backgroundColor: String,
        textColor: String,
        fontFamily: String = "",
        borderDepth: Float = 0.5f
    ) {
        subtitleTextView?.post {
            val view = subtitleTextView ?: return@post
            val nextStyle = OverlayStyle(
                fontSize = fontSize,
                backgroundColor = backgroundColor,
                textColor = textColor,
                fontFamily = fontFamily,
                borderDepth = borderDepth
            )
            if (appliedStyle == nextStyle) return@post
            val parsedTextColor: Int
            val parsedBackgroundColor: Int
            val parsedTypeface: android.graphics.Typeface
            try {
                if (!fontSize.isFinite() || fontSize <= 0f) return@post
                if (!borderDepth.isFinite() || borderDepth < 0f) return@post
                parsedTextColor = Color.parseColor(textColor)
                parsedBackgroundColor = Color.parseColor(backgroundColor)
                parsedTypeface = if (fontFamily.isNotEmpty()) {
                    android.graphics.Typeface.create(fontFamily, android.graphics.Typeface.NORMAL)
                } else {
                    android.graphics.Typeface.DEFAULT
                }
            } catch (_: Exception) {
                // Ignore invalid style inputs without partially mutating the view.
                return@post
            }

            val borderExtraDp = if (borderDepth > 0f) borderDepth * 4f else 0f
            val hPad = dpInt(20f + borderExtraDp)
            val vPad = dpInt(10f + borderExtraDp)
            val cornerRadiusPx = dp(minOf(fontSize * 0.9f, 24f))
            val shape = GradientDrawable().apply {
                cornerRadius = cornerRadiusPx
                setColor(parsedBackgroundColor)
                if (borderDepth > 0f) {
                    setStroke(dpInt(borderDepth * 4f).coerceAtLeast(1), subtitleBorderColor(parsedBackgroundColor))
                } else {
                    setStroke(0, Color.TRANSPARENT)
                }
            }

            currentCornerRadiusPx = cornerRadiusPx
            view.textSize = fontSize
            view.setPadding(hPad, vPad, hPad, vPad)
            view.setTextColor(parsedTextColor)
            view.background = shape
            view.typeface = parsedTypeface
            view.setShadowLayer(dp(4f), 0f, dp(2f), Color.parseColor("#80000000"))
            appliedStyle = nextStyle
            lastAppliedDensityDpi = resources.configuration.densityDpi
            lastAppliedFontScale = resources.configuration.fontScale
            appliedContent?.let { content ->
                val area = displaySafeArea()
                renderContent(view, content, area)
                val previousX = params.x
                val previousY = params.y
                val (measuredW, measuredH) = measureOverlaySize(view, area)
                clampParamsToDisplayBounds(view, measuredW, measuredH, area)
                if (params.x != previousX || params.y != previousY) {
                    updateOverlayLayout(view)
                }
            }
        }
    }

    private fun removeOverlayView() {
        snapAnimator?.cancel()
        snapAnimator = null
        appliedStyle = null
        appliedContent = null
        dragSafeArea = null
        dragLayoutUpdatePending = false
        val view = subtitleTextView
        subtitleTextView = null
        if (view != null) {
            view.animate().cancel()
            view.removeCallbacks(applyPendingDragLayout)
            try {
                windowManager.removeView(view)
            } catch (_: IllegalArgumentException) {
            }
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        removeOverlayView()
    }
}
