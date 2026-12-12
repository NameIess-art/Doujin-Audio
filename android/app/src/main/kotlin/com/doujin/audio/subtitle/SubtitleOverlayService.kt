package com.doujin.audio.subtitle

import android.annotation.SuppressLint
import android.app.Service
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Binder
import android.os.Build
import android.os.IBinder
import android.text.Spannable
import android.text.SpannableString
import android.text.TextPaint
import android.text.TextUtils
import android.text.style.RelativeSizeSpan
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.TextView
import kotlin.math.roundToInt

private const val INITIAL_WIDTH_DP = 160f
private const val SOURCE_SIZE_RATIO = 0.72f

class SubtitleOverlayService : Service() {

    private lateinit var windowManager: WindowManager
    private var subtitleTextView: TextView? = null
    private lateinit var params: WindowManager.LayoutParams
    private val binder = LocalBinder()
    private var appliedStyle: OverlayStyle? = null
    private var appliedContent: SubtitleOverlayContent? = null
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
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        )

        params.gravity = Gravity.CENTER_HORIZONTAL or Gravity.BOTTOM
        params.y = 100 
        params.x = 0

        val textView = TextView(this).apply {
            minLines = 1
            fontFeatureSettings = "'tnum'"
            setTextColor(Color.WHITE)
            textSize = 16f
            setPadding(dpInt(22f), dpInt(12f), dpInt(22f), dpInt(12f))
            gravity = Gravity.CENTER
            includeFontPadding = false
            
            // Initial style
            val shape = GradientDrawable().apply {
                cornerRadius = dp(16f * 1.2f)
                setColor(Color.parseColor("#33000000"))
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

    internal fun updateSubtitle(content: SubtitleOverlayContent) {
        val view = subtitleTextView ?: return
        view.post {
            if (subtitleTextView !== view || appliedContent == content) return@post
            val previous = appliedContent
            appliedContent = content
            val source = content.source
            if (source == null) {
                view.text = content.text
            } else {
                val labelPaint = TextPaint(view.paint).apply { textSize *= SOURCE_SIZE_RATIO }
                val maxWidth = (resources.displayMetrics.widthPixels - view.paddingLeft - view.paddingRight)
                    .coerceAtLeast(0)
                val label = TextUtils.ellipsize(source, labelPaint, maxWidth.toFloat(), TextUtils.TruncateAt.END)
                view.text = if (label.isEmpty()) content.text else {
                    val text = if (content.text.isEmpty()) "$label" else "$label\n${content.text}"
                    SpannableString(text).apply {
                        setSpan(RelativeSizeSpan(SOURCE_SIZE_RATIO), 0, label.length, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                    }
                }
            }

            if (content.text.isEmpty() && (source == null || previous?.source == source)) {
                // Subtitle gaps keep the previous cue's bounds.
                params.width = view.width.takeIf { it > 0 } ?: dpInt(INITIAL_WIDTH_DP)
                params.height = view.height.takeIf { it > 0 }
                    ?: WindowManager.LayoutParams.WRAP_CONTENT
            } else {
                if (params.width == WindowManager.LayoutParams.WRAP_CONTENT &&
                    params.height == WindowManager.LayoutParams.WRAP_CONTENT) return@post
                params.width = WindowManager.LayoutParams.WRAP_CONTENT
                params.height = WindowManager.LayoutParams.WRAP_CONTENT
            }
            updateOverlayLayout(view)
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
                    cornerRadius = dp(fontSize * 1.2f)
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
