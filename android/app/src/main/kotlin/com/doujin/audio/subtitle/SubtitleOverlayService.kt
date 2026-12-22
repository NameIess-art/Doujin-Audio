package com.doujin.audio.subtitle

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
import android.text.style.LineHeightSpan
import android.text.style.RelativeSizeSpan
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.TextView
import kotlin.math.roundToInt

private const val INITIAL_WIDTH_DP = 160f
private const val SOURCE_SIZE_RATIO = 0.72f
private const val GROUP_SPACING_DP = 8f

class SubtitleOverlayService : Service() {

    private lateinit var windowManager: WindowManager
    private var subtitleTextView: TextView? = null
    private lateinit var params: WindowManager.LayoutParams
    private val binder = LocalBinder()
    private var appliedStyle: OverlayStyle? = null
    private var appliedContent: List<SubtitleOverlayEntry>? = null
    private var dragLayoutUpdatePending = false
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

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        val view = subtitleTextView ?: return
        val content = appliedContent ?: return
        renderContent(view, content)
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

        params.alpha = 0f
        params.gravity = Gravity.CENTER_HORIZONTAL or Gravity.BOTTOM
        params.y = dpInt(100f)
        params.x = 0

        val textView = TextView(this).apply {
            minLines = 1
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
                cornerRadius = dp(16f * 0.9f)
                setColor(Color.parseColor("#33000000"))
                setStroke(dpInt(2f), Color.parseColor("#40FFFFFF"))
            }
            background = shape
        }

        textView.setOnTouchListener(object : View.OnTouchListener {
            private var initialX = 0
            private var initialY = 0
            private var initialTouchX = 0f
            private var initialTouchY = 0f

            override fun onTouch(v: View, event: MotionEvent): Boolean {
                when (event.action) {
                    MotionEvent.ACTION_DOWN -> {
                        initialX = params.x
                        initialY = params.y
                        initialTouchX = event.rawX
                        initialTouchY = event.rawY
                        return true
                    }
                    MotionEvent.ACTION_MOVE -> {
                        val nextX = initialX + (event.rawX - initialTouchX).toInt()
                        val nextY = initialY - (event.rawY - initialTouchY).toInt()
                        if (nextX != params.x || nextY != params.y) {
                            params.x = nextX
                            params.y = nextY
                            if (subtitleTextView === textView && !dragLayoutUpdatePending) {
                                dragLayoutUpdatePending = true
                                textView.postOnAnimation(applyPendingDragLayout)
                            }
                        }
                        return true
                    }
                    MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                        if (dragLayoutUpdatePending) {
                            dragLayoutUpdatePending = false
                            textView.removeCallbacks(applyPendingDragLayout)
                            if (subtitleTextView === textView) {
                                updateOverlayLayout(textView)
                            }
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
            appliedStyle = null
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
            val previousFlags = params.flags
            // Android 12+ can block touches through an overlay even with a transparent drawable.
            val blank = noCues && content.none { !it.source.isNullOrBlank() }
            params.alpha = if (blank) 0f else 1f
            params.flags = if (blank) {
                params.flags or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
            } else {
                params.flags and WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE.inv()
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
            renderContent(view, content)
            if (params.width != previousWidth || params.height != previousHeight || params.flags != previousFlags) {
                updateOverlayLayout(view)
            }
        }
    }

    private fun renderContent(view: TextView, content: List<SubtitleOverlayEntry>) {
        val labelPaint = TextPaint(view.paint).apply { textSize *= SOURCE_SIZE_RATIO }
        val displayWidth = resources.displayMetrics.widthPixels
        val width = if (params.width > 0) minOf(params.width, displayWidth) else displayWidth
        val textWidth = (width - view.paddingLeft - view.paddingRight).coerceAtLeast(0).toFloat()
        val sourceColor = run {
            val baseColor = view.currentTextColor
            val alpha = (Color.alpha(baseColor) * 0.75f).toInt().coerceIn(0, 255)
            Color.argb(alpha, Color.red(baseColor), Color.green(baseColor), Color.blue(baseColor))
        }
        view.text = SpannableStringBuilder().apply {
            for ((text, source) in content) {
                val cleanedSource = source?.trimEnd(' ', '\t', ':', '\uFF1A')?.takeIf { it.isNotEmpty() }
                val label = cleanedSource?.let {
                    TextUtils.ellipsize(it, labelPaint, textWidth, TextUtils.TruncateAt.END)
                }
                val hasLabel = !label.isNullOrEmpty()
                if (!hasLabel && text.isEmpty()) continue
                if (isNotEmpty()) {
                    append('\n')
                    val start = length
                    append('\n')
                    setSpan(GroupSpacing(dpInt(GROUP_SPACING_DP)), start, length, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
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
            view.textSize = fontSize
            val borderExtraDp = if (borderDepth > 0f) borderDepth * 4f else 0f
            val hPad = dpInt(20f + borderExtraDp)
            val vPad = dpInt(10f + borderExtraDp)
            view.setPadding(hPad, vPad, hPad, vPad)
            try {
                view.setTextColor(Color.parseColor(textColor))
                
                val shape = GradientDrawable().apply {
                    cornerRadius = dp(minOf(fontSize * 0.9f, 24f))
                    setColor(Color.parseColor(backgroundColor))
                    if (borderDepth > 0) {
                        setStroke(dpInt(borderDepth * 4).coerceAtLeast(1), Color.parseColor("#40FFFFFF"))
                    }
                }
                view.background = shape

                if (fontFamily.isNotEmpty()) {
                    val tf = android.graphics.Typeface.create(fontFamily, android.graphics.Typeface.NORMAL)
                    view.typeface = tf
                } else {
                    view.typeface = android.graphics.Typeface.DEFAULT
                }

                view.setShadowLayer(dp(4f), 0f, dp(2f), Color.parseColor("#80000000"))
                appliedStyle = nextStyle
                appliedContent?.let { renderContent(view, it) }
            } catch (e: Exception) {
                // Ignore invalid colors
            }
        }
    }

    private fun removeOverlayView() {
        appliedStyle = null
        appliedContent = null
        dragLayoutUpdatePending = false
        val view = subtitleTextView
        subtitleTextView = null
        if (view != null) {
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
