package com.doujin.audio

import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.os.Looper
import android.text.Spanned
import android.text.style.ForegroundColorSpan
import android.text.style.LeadingMarginSpan
import android.text.style.RelativeSizeSpan
import android.view.View
import android.view.WindowManager
import android.widget.TextView
import com.doujin.audio.subtitle.SubtitleOverlayEntry
import com.doujin.audio.subtitle.SubtitleOverlayService
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.shadows.ShadowSettings
import org.robolectric.shadows.ShadowWindowManagerImpl
import org.robolectric.shadow.api.Shadow

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], manifest = Config.NONE)
class SubtitleOverlayServiceTest {
    @Test
    fun `empty subtitle preserves bounds and passes touches through until content returns`() {
        ShadowSettings.setCanDrawOverlays(true)
        val controller = Robolectric.buildService(SubtitleOverlayService::class.java).create()
        try {
            val service = controller.get()
            val manager = service.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            val window = Shadow.extract<ShadowWindowManagerImpl>(manager).views.single() as TextView
            val looper = shadowOf(Looper.getMainLooper())

            fun checkTouchable(expected: Boolean) {
                val params = window.layoutParams as WindowManager.LayoutParams
                assertEquals(expected, params.flags and WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE == 0)
                assertEquals(if (expected) 1f else 0f, params.alpha, 0f)
            }

            service.setStyle(16f, "#00000000", "#FFFFFFFF", "", 0f)
            looper.idle()
            checkTouchable(false)
            assertEquals(View.VISIBLE, window.visibility)
            assertTrue(window.text.isEmpty())
            val initialHeight = window.height
            assertTrue(initialHeight > 0)

            val multiline = "First line of the subtitle\nSecond line\nThird line"
            service.updateSubtitle(listOf(SubtitleOverlayEntry(multiline, null)))
            looper.idle()
            assertEquals(multiline, window.text.toString())
            checkTouchable(true)
            val cueWidth = window.width
            val cueHeight = window.height
            assertTrue(cueHeight > initialHeight)

            service.updateSubtitle(listOf(SubtitleOverlayEntry("", null)))
            looper.idle()
            assertEquals(View.VISIBLE, window.visibility)
            assertTrue(window.text.isEmpty())
            assertEquals(cueWidth, window.width)
            assertEquals(cueHeight, window.height)
            checkTouchable(false)

            service.updateSubtitle(listOf(SubtitleOverlayEntry("Short cue", null)))
            looper.idle()
            assertEquals("Short cue", window.text.toString())
            assertTrue(window.width < cueWidth)
            assertTrue(window.height < cueHeight)
            checkTouchable(true)

            service.updateSubtitle(emptyList())
            looper.idle()
            checkTouchable(false)
            service.updateSubtitle(listOf(SubtitleOverlayEntry("", "Audio A")))
            looper.idle()
            checkTouchable(true)
        } finally {
            controller.destroy()
            ShadowSettings.setCanDrawOverlays(false)
        }
    }

    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    fun `source labels align left and ellipsize with spacing between audio groups`() {
        ShadowSettings.setCanDrawOverlays(true)
        val controller = Robolectric.buildService(SubtitleOverlayService::class.java).create()
        try {
            val service = controller.get()
            val manager = service.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            val window = Shadow.extract<ShadowWindowManagerImpl>(manager).views.single() as TextView
            val looper = shadowOf(Looper.getMainLooper())

            val first = SubtitleOverlayEntry("First cue", "Audio A:")
            val second = SubtitleOverlayEntry("Second cue", "Audio B：")
            service.updateSubtitle(listOf(first, second))
            looper.idle()
            val caption = window.text as Spanned
            assertEquals("Audio A\nFirst cue\n\nAudio B\nSecond cue", caption.toString())
            val labels = caption.getSpans(0, caption.length, RelativeSizeSpan::class.java)
            assertEquals(
                listOf("Audio A", "Audio B"),
                labels.map { caption.subSequence(caption.getSpanStart(it), caption.getSpanEnd(it)).toString() }
            )
            assertTrue(labels.all { it.sizeChange < 1f })
            val colorSpans = caption.getSpans(0, caption.length, ForegroundColorSpan::class.java)
            assertEquals(2, colorSpans.size)
            val defaultColor = window.currentTextColor
            val expectedDefaultAlpha = kotlin.math.round(Color.alpha(defaultColor) * 0.75f).toInt()
            assertTrue(
                colorSpans.all {
                    Color.alpha(it.foregroundColor) == expectedDefaultAlpha &&
                        Color.red(it.foregroundColor) == Color.red(defaultColor) &&
                        Color.green(it.foregroundColor) == Color.green(defaultColor) &&
                        Color.blue(it.foregroundColor) == Color.blue(defaultColor)
                }
            )

            // Custom translucent text color scales alpha to 75% while preserving RGB.
            service.setStyle(18f, "#CC000000", "#C83399CC")
            looper.idle()
            val styledCaption = window.text as Spanned
            val styledSpans = styledCaption.getSpans(0, styledCaption.length, ForegroundColorSpan::class.java)
            assertEquals(2, styledSpans.size)
            val expectedCustomAlpha = kotlin.math.round(0xC8 * 0.75f).toInt()
            assertTrue(
                styledSpans.all {
                    Color.alpha(it.foregroundColor) == expectedCustomAlpha &&
                        Color.red(it.foregroundColor) == 0x33 &&
                        Color.green(it.foregroundColor) == 0x99 &&
                        Color.blue(it.foregroundColor) == 0xCC
                }
            )
            // Restore default style before checking line layout metrics.
            service.setStyle(18f, "#CC000000", "#FFFFFFFF")
            looper.idle()
            val layout = window.layout
            assertEquals(0f, layout.getLineLeft(0), 0.01f)
            assertEquals(0f, layout.getLineLeft(3), 0.01f)
            assertTrue(layout.getLineLeft(1) > 0f || layout.getLineLeft(4) > 0f)
            val expectedGap = (8 * service.resources.displayMetrics.density + 0.5f).toInt()
            assertEquals(expectedGap, layout.getLineTop(3) - layout.getLineTop(2))

            service.updateSubtitle(listOf(first.copy(text = ""), second))
            looper.idle()
            assertEquals("Audio A\n\nAudio B\nSecond cue", window.text.toString())

            service.updateSubtitle(listOf(first.copy(source = "Long title ".repeat(50)), second))
            looper.idle()
            assertTrue(window.text.toString().lineSequence().first().endsWith("\u2026"))
            assertEquals(5, window.layout.lineCount)

            service.updateSubtitle(listOf(second.copy(source = null)))
            looper.idle()
            assertEquals("Second cue", window.text.toString())
        } finally {
            controller.destroy()
            ShadowSettings.setCanDrawOverlays(false)
        }
    }

    @Test
    fun `missing overlay permission skips window attachment without crashing destroy`() {
        ShadowSettings.setCanDrawOverlays(false)
        val controller = Robolectric.buildService(SubtitleOverlayService::class.java).create()
        try {
            val service = controller.get()
            val manager = service.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            assertTrue(Shadow.extract<ShadowWindowManagerImpl>(manager).views.isEmpty())
            assertFalse(service.ensureOverlayAttached())

            ShadowSettings.setCanDrawOverlays(true)
            assertTrue(service.ensureOverlayAttached())
            assertEquals(1, Shadow.extract<ShadowWindowManagerImpl>(manager).views.size)
        } finally {
            controller.destroy()
            ShadowSettings.setCanDrawOverlays(false)
        }
    }

    @Test
    fun `removes overlay when task is removed`() {
        ShadowSettings.setCanDrawOverlays(true)
        val controller = Robolectric.buildService(SubtitleOverlayService::class.java).create()
        try {
            val service = controller.get()
            val manager = service.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            assertEquals(1, Shadow.extract<ShadowWindowManagerImpl>(manager).views.size)

            service.onTaskRemoved(Intent())
            assertTrue(Shadow.extract<ShadowWindowManagerImpl>(manager).views.isEmpty())
            assertTrue(shadowOf(service).isStoppedBySelf)
        } finally {
            controller.destroy()
            ShadowSettings.setCanDrawOverlays(false)
        }
    }

    @Test
    fun `unbinding removes overlay view immediately for pure bound lifecycle`() {
        ShadowSettings.setCanDrawOverlays(true)
        val controller = Robolectric.buildService(SubtitleOverlayService::class.java).create()
        try {
            val service = controller.get()
            val manager = service.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            assertEquals(1, Shadow.extract<ShadowWindowManagerImpl>(manager).views.size)

            assertFalse(service.onUnbind(Intent()))
            assertTrue(Shadow.extract<ShadowWindowManagerImpl>(manager).views.isEmpty())
        } finally {
            controller.destroy()
            ShadowSettings.setCanDrawOverlays(false)
        }
    }

    @Test
    fun `setStyle deduplicates identical style parameters without recreating background`() {
        ShadowSettings.setCanDrawOverlays(true)
        val controller = Robolectric.buildService(SubtitleOverlayService::class.java).create()
        try {
            val service = controller.get()
            val manager = service.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            val window = Shadow.extract<ShadowWindowManagerImpl>(manager).views.single() as TextView
            val looper = shadowOf(Looper.getMainLooper())

            service.setStyle(18f, "#88000000", "#FFFFFFFF", "", 0.5f)
            looper.idle()
            val firstBackground = window.background

            service.setStyle(18f, "#88000000", "#FFFFFFFF", "", 0.5f)
            looper.idle()
            assertTrue(window.background === firstBackground)

            service.setStyle(20f, "#88000000", "#FFFFFFFF", "", 0.5f)
            looper.idle()
            assertTrue(window.background !== firstBackground)
        } finally {
            controller.destroy()
            ShadowSettings.setCanDrawOverlays(false)
        }
    }

    @Test
    fun `updateSubtitle ignores IllegalArgumentException when overlay view is already detached`() {
        ShadowSettings.setCanDrawOverlays(true)
        val controller = Robolectric.buildService(SubtitleOverlayService::class.java).create()
        try {
            val service = controller.get()
            val manager = service.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            val window = Shadow.extract<ShadowWindowManagerImpl>(manager).views.single() as TextView
            val looper = shadowOf(Looper.getMainLooper())

            // Detach the view behind the service's back so updateViewLayout throws IllegalArgumentException.
            manager.removeView(window)
            service.updateSubtitle(listOf(SubtitleOverlayEntry("Detached update", null)))
            looper.idle()
            assertEquals("Detached update", window.text.toString())
        } finally {
            controller.destroy()
            ShadowSettings.setCanDrawOverlays(false)
        }
    }

    @Test
    fun `createOverlay clamps out-of-bounds restored coordinates to display safe area`() {
        ShadowSettings.setCanDrawOverlays(true)
        val app = org.robolectric.RuntimeEnvironment.getApplication()
        app.getSharedPreferences("subtitle_overlay_position", Context.MODE_PRIVATE)
            .edit()
            .putInt("x", 9999)
            .putInt("y", 9999)
            .commit()
        val controller = Robolectric.buildService(SubtitleOverlayService::class.java).create()
        try {
            val service = controller.get()
            val manager = service.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            val window = Shadow.extract<ShadowWindowManagerImpl>(manager).views.single()
            val params = window.layoutParams as WindowManager.LayoutParams
            val dm = service.resources.displayMetrics
            assertTrue(params.x < dm.widthPixels)
            assertTrue(params.y < dm.heightPixels)
        } finally {
            controller.destroy()
            ShadowSettings.setCanDrawOverlays(false)
        }
    }

    @Test
    fun `updateSubtitle clamps vertical position after measuring expanded multiline content`() {
        ShadowSettings.setCanDrawOverlays(true)
        val app = org.robolectric.RuntimeEnvironment.getApplication()
        app.getSharedPreferences("subtitle_overlay_position", Context.MODE_PRIVATE)
            .edit()
            .putInt("x", 0)
            .putInt("y", 9999)
            .commit()
        val controller = Robolectric.buildService(SubtitleOverlayService::class.java).create()
        try {
            val service = controller.get()
            val manager = service.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            val window = Shadow.extract<ShadowWindowManagerImpl>(manager).views.single() as TextView
            val looper = shadowOf(Looper.getMainLooper())

            service.updateSubtitle(listOf(SubtitleOverlayEntry("Single line", null)))
            looper.idle()
            val singleLineY = (window.layoutParams as WindowManager.LayoutParams).y

            val tallContent = (1..8).joinToString("\n") { "Subtitle line $it" }
            service.updateSubtitle(listOf(SubtitleOverlayEntry(tallContent, null)))
            looper.idle()
            val multilineY = (window.layoutParams as WindowManager.LayoutParams).y
            assertTrue(multilineY < singleLineY)
        } finally {
            controller.destroy()
            ShadowSettings.setCanDrawOverlays(false)
        }
    }

    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    fun `source labels inset from large corner radius and cap width below full screen`() {
        ShadowSettings.setCanDrawOverlays(true)
        val controller = Robolectric.buildService(SubtitleOverlayService::class.java).create()
        try {
            val service = controller.get()
            val manager = service.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            val window = Shadow.extract<ShadowWindowManagerImpl>(manager).views.single() as TextView
            val looper = shadowOf(Looper.getMainLooper())

            // fontSize = 26 -> cornerRadius = 24dp > paddingLeft (20dp with borderDepth = 0).
            service.setStyle(26f, "#CC000000", "#FFFFFFFF", "", 0f)
            service.updateSubtitle(
                listOf(
                    SubtitleOverlayEntry("Hi", "Very long multi session source label ".repeat(10)),
                    SubtitleOverlayEntry("Yo", "Audio B")
                )
            )
            looper.idle()
            val caption = window.text as Spanned
            val margins = caption.getSpans(0, caption.length, LeadingMarginSpan.Standard::class.java)
            assertEquals(2, margins.size)
            assertTrue(margins.all { it.getLeadingMargin(true) > 0 })
            val screenWidth = service.resources.displayMetrics.widthPixels
            assertTrue(window.width < (screenWidth * 0.85f).toInt())
        } finally {
            controller.destroy()
            ShadowSettings.setCanDrawOverlays(false)
        }
    }

    @Test
    fun `setStyle validates inputs atomically without partial mutation on invalid color`() {
        ShadowSettings.setCanDrawOverlays(true)
        val controller = Robolectric.buildService(SubtitleOverlayService::class.java).create()
        try {
            val service = controller.get()
            val manager = service.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            val window = Shadow.extract<ShadowWindowManagerImpl>(manager).views.single() as TextView
            val looper = shadowOf(Looper.getMainLooper())

            service.setStyle(18f, "#88000000", "#FF112233", "", 0.5f)
            looper.idle()
            val expectedTextSize = window.textSize
            val expectedTextColor = window.currentTextColor
            val expectedBackground = window.background
            val expectedPaddingLeft = window.paddingLeft

            // Valid textColor and fontSize, but invalid backgroundColor must leave view untouched.
            service.setStyle(24f, "invalid-bg", "#FFFF0000", "", 1.5f)
            looper.idle()
            assertEquals(expectedTextSize, window.textSize, 0.01f)
            assertEquals(expectedTextColor, window.currentTextColor)
            assertTrue(window.background === expectedBackground)
            assertEquals(expectedPaddingLeft, window.paddingLeft)
        } finally {
            controller.destroy()
            ShadowSettings.setCanDrawOverlays(false)
        }
    }
}
