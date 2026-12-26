package com.doujin.audio

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.GradientDrawable
import android.graphics.PorterDuffColorFilter
import android.os.Build
import android.os.Bundle
import android.view.View
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.RemoteViews
import android.widget.TextView
import com.doujin.audio.player.widget.CompactPlaybackWidget
import com.doujin.audio.player.widget.PlaybackWidget
import com.doujin.audio.player.widget.PlaybackWidgetState
import com.doujin.audio.player.widget.PlaybackWidgetTheme
import com.doujin.audio.player.notification.PlaybackDetailIntent
import com.doujin.audio.player.widget.SquarePlaybackWidget
import com.doujin.audio.player.widget.StandardPlaybackWidget
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], qualifiers = "en-rUS-mdpi")
class PlaybackWidgetTest {
    private val context: Context get() = RuntimeEnvironment.getApplication()

    @Test
    fun `standard keeps readable transport icons and full width fallback at minimum width`() {
        val state = PlaybackWidgetState("s", "Track", "Cue", null, true, true, true)
        val root = StandardPlaybackWidget().render(context, state, 110).apply(context, FrameLayout(context))
        for (width in listOf(230, 320)) {
            root.measure(
                View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(110, View.MeasureSpec.EXACTLY)
            )
            root.layout(0, 0, width, 110)
            for (id in listOf(R.id.widget_previous, R.id.widget_next)) {
                val button = root.findViewById<View>(id)
                assertTrue(button.width - button.paddingLeft - button.paddingRight >= 20)
            }
            val cover = root.findViewById<View>(R.id.widget_art_placeholder)
            assertEquals(width, cover.width)
        }
    }

    @Test
    fun `compact prioritizes title at large fonts through partial updates and restores both lines on resize`() {
        val large = context.createConfigurationContext(Configuration().apply { fontScale = 2f })
        val provider = CompactPlaybackWidget()
        val state = PlaybackWidgetState("s", "Track", null, null, true, true, true)
        val root = provider.render(large, state, 48).apply(large, FrameLayout(large))
        val title = root.findViewById<TextView>(R.id.widget_title)
        val slot = root.findViewById<View>(R.id.widget_subtitle_slot)
        assertEquals(View.VISIBLE, title.visibility)
        assertEquals(View.GONE, slot.visibility)
        RemoteViews(large.packageName, R.layout.widget_compact).apply {
            setTextViewText(R.id.widget_subtitle, "Cue")
            setViewVisibility(R.id.widget_subtitle, View.VISIBLE)
        }.reapply(large, root)
        assertEquals(View.GONE, slot.visibility)
        provider.render(large, state.copy(subtitle = "Cue"), 90).reapply(large, root)
        assertEquals(View.VISIBLE, title.visibility)
        assertEquals(View.VISIBLE, slot.visibility)
        provider.render(large, null, 48).reapply(large, root)
        assertEquals(View.GONE, title.visibility)
        assertEquals(View.VISIBLE, slot.visibility)
    }

    @Test
    fun `widget body targets its own session while idle opens the app`() {
        val app = RuntimeEnvironment.getApplication()
        val provider = CompactPlaybackWidget()
        val state = PlaybackWidgetState("a/b", "Rain", null, null, true, true, true)
        val first = provider.render(context, state, 52).apply(context, FrameLayout(context))
        val second = provider.render(context, state.copy(sessionId = "other"), 52).apply(context, FrameLayout(context))
        for ((view, expected) in listOf(first to "a/b", second to "other")) {
            assertTrue(view.performClick())
            assertEquals(expected, PlaybackDetailIntent.read(shadowOf(app).nextStartedActivity))
        }
        provider.render(context, null, 52).reapply(context, first)
        assertTrue(first.performClick())
        assertEquals(null, PlaybackDetailIntent.read(shadowOf(app).nextStartedActivity))
    }

    @Test
    @Config(sdk = [26, 33], qualifiers = "en-rUS-night-mdpi")
    fun `widget colors follow system night mode and explicit app overrides across rebinds`() {
        val palette = mapOf(
            "lightSurface" to 0xfffff0f5.toInt(), "lightBorder" to 0x57c5c8ce.toInt(),
            "lightSoft" to 0xffffd9e2.toInt(), "lightTitle" to 0xff30101a.toInt(),
            "lightSubtitle" to 0xff603850.toInt(), "lightPrimary" to 0xffac0053.toInt(),
            "lightOnPrimary" to 0xffffffff.toInt(), "darkSurface" to 0xff000000.toInt(),
            "darkBorder" to 0x4d534347.toInt(), "darkSoft" to 0xff5b3140.toInt(),
            "darkTitle" to 0xfffdfafe.toInt(), "darkSubtitle" to 0xffd8bec7.toInt(),
            "darkPrimary" to 0xffff9eb5.toInt(), "darkOnPrimary" to 0xff481225.toInt()
        )
        val paused = PlaybackWidgetState("s", "Rain", "Evening", null, false, true, false)
        val coverArt = Bitmap.createBitmap(64, 64, Bitmap.Config.ARGB_8888)
        for (provider in listOf(StandardPlaybackWidget(), CompactPlaybackWidget(), SquarePlaybackWidget())) {
            PlaybackWidgetTheme.sync(context, "system", palette)
            val root = provider.render(context, paused, 140).apply(context, FrameLayout(context))
            fun tint(id: Int) = shadowOf(
                root.findViewById<ImageView>(id).colorFilter as PorterDuffColorFilter
            ).color
            fun checkNoCoverColors(prefix: String) {
                assertEquals(View.GONE, root.findViewById<View>(R.id.widget_scrim).visibility)
                assertEquals(palette[prefix + "Title"], root.findViewById<TextView>(R.id.widget_title).currentTextColor)
                assertEquals(palette[prefix + "Subtitle"], root.findViewById<TextView>(R.id.widget_subtitle).currentTextColor)
                assertEquals(palette[prefix + "Surface"], tint(R.id.widget_background))
                val borderView = root.findViewById<ImageView>(R.id.widget_border)
                val expectedBorder = palette[prefix + "Border"]!!
                if (Build.VERSION.SDK_INT >= 31) {
                    assertEquals(expectedBorder, borderView.imageTintList?.defaultColor)
                    assertEquals(palette[prefix + "Title"], root.findViewById<ImageView>(R.id.widget_previous).imageTintList?.defaultColor)
                    assertEquals(palette[prefix + "Title"], root.findViewById<ImageView>(R.id.widget_next).imageTintList?.defaultColor)
                } else {
                    assertEquals(expectedBorder or 0xFF000000.toInt(), tint(R.id.widget_border))
                    assertEquals(Color.alpha(expectedBorder), borderView.imageAlpha)
                    assertEquals(palette[prefix + "Title"], tint(R.id.widget_previous))
                    assertEquals(palette[prefix + "Title"], tint(R.id.widget_next))
                }
                assertEquals(palette[prefix + "Soft"], tint(R.id.widget_art_placeholder))
                assertEquals(palette[prefix + "Primary"], tint(R.id.widget_art_placeholder_icon))
                assertEquals(palette[prefix + "Primary"], tint(R.id.widget_toggle_background))
                assertEquals(palette[prefix + "OnPrimary"], tint(R.id.widget_toggle))
            }
            checkNoCoverColors("dark")
            val artwork = palette + ("darkPrimary" to 0xff85e1ff.toInt())
            provider.render(context, paused.copy(coverColors = artwork), 140).reapply(context, root)
            assertEquals(artwork["darkPrimary"], tint(R.id.widget_toggle_background))
            provider.render(context, paused.copy(artwork = coverArt), 140).reapply(context, root)
            assertEquals(View.VISIBLE, root.findViewById<View>(R.id.widget_scrim).visibility)
            assertEquals(Color.WHITE, root.findViewById<TextView>(R.id.widget_title).currentTextColor)
            assertEquals(0xE6FFFFFF.toInt(), root.findViewById<TextView>(R.id.widget_subtitle).currentTextColor)
            if (Build.VERSION.SDK_INT >= 31) {
                assertEquals(Color.WHITE, root.findViewById<ImageView>(R.id.widget_previous).imageTintList?.defaultColor)
                assertEquals(Color.WHITE, root.findViewById<ImageView>(R.id.widget_next).imageTintList?.defaultColor)
            } else {
                assertEquals(Color.WHITE, tint(R.id.widget_previous))
                assertEquals(Color.WHITE, tint(R.id.widget_next))
            }
            provider.render(context, paused, 140).reapply(context, root)
            checkNoCoverColors("dark")
            PlaybackWidgetTheme.sync(context, "light", palette)
            provider.render(context, paused.copy(playing = true), 140).reapply(context, root)
            checkNoCoverColors("light")
            PlaybackWidgetTheme.sync(context, "dark", palette)
            provider.render(context, null, 140).reapply(context, root)
            checkNoCoverColors("dark")
        }
    }

    @Test
    @Config(qualifiers = "ja-rJP-night-mdpi")
    fun `square keeps the current cue at both small and large sizes`() {
        val widget = SquarePlaybackWidget()
        val state = PlaybackWidgetState("session", "雨音", "夜", null, false, true, false)
        val root = widget.render(context, state, 110).apply(context, FrameLayout(context))
        val subtitle = root.findViewById<TextView>(R.id.widget_subtitle)
        assertEquals(View.VISIBLE, subtitle.visibility)
        widget.render(context, state, 160).reapply(context, root)
        assertEquals(View.VISIBLE, subtitle.visibility)
        assertEquals("夜", subtitle.text)
        assertEquals("再生", root.findViewById<View>(R.id.widget_toggle).contentDescription)
        assertFalse(root.findViewById<View>(R.id.widget_next).isEnabled)
    }

    @Test
    fun `all layouts apply and safely rebind from live to private and idle`() {
        val cover = Bitmap.createBitmap(640, 480, Bitmap.Config.ARGB_8888)
        val live = PlaybackWidgetState("session", "Midnight Rain", "Nature", cover, true, false, true)
        val sizes = listOf(
            Triple(StandardPlaybackWidget(), 280, 120),
            Triple(CompactPlaybackWidget(), 280, 48),
            Triple(SquarePlaybackWidget(), 120, 120)
        )
        for ((provider, width, height) in sizes) {
            val root = provider.render(context, live, height).apply(context, FrameLayout(context))
            root.measure(
                View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY)
            )
            root.layout(0, 0, width, height)
            val title = root.findViewById<TextView>(R.id.widget_title)
            val toggle = root.findViewById<View>(R.id.widget_toggle)
            val toggleContainer = toggle.parent as View
            assertEquals(live.title, title.text)
            assertEquals("Pause", toggle.contentDescription)
            assertTrue(toggle.height >= 36)
            assertEquals(toggleContainer.width, toggleContainer.height)
            assertFalse(root.findViewById<View>(R.id.widget_previous).isEnabled)
            assertTrue(root.findViewById<View>(R.id.widget_next).isEnabled)
            assertEquals(View.VISIBLE, root.findViewById<View>(R.id.widget_art).visibility)
            assertEquals(View.GONE, root.findViewById<View>(R.id.widget_art_placeholder).visibility)
            assertFalse(cover.isRecycled)
            val hidden = live.copy(title = null, subtitle = null, artwork = null, playing = false)
            provider.render(context, hidden, height).reapply(context, root)
            assertEquals(View.GONE, root.findViewById<View>(R.id.widget_art).visibility)
            assertEquals(View.VISIBLE, root.findViewById<View>(R.id.widget_art_placeholder).visibility)
            assertEquals("Doujin Audio", title.text)
            assertEquals(View.GONE, root.findViewById<View>(R.id.widget_subtitle).visibility)
            assertEquals("Play", toggle.contentDescription)
            provider.render(context, null, height).reapply(context, root)
            assertEquals(View.GONE, root.findViewById<View>(R.id.widget_controls).visibility)
            assertEquals("Tap to open", root.findViewById<TextView>(R.id.widget_subtitle).text)
            assertTrue(root.hasOnClickListeners())
        }
    }

    @Test
    fun `widget displays work subtitle when live cue is absent and restores it after cue clears`() {
        val state = PlaybackWidgetState(
            sessionId = "session",
            title = "Track 01",
            subtitle = null,
            artwork = null,
            playing = true,
            previous = false,
            next = true,
            workSubtitle = "RJ123456 Rainy Night"
        )
        for (provider in listOf(StandardPlaybackWidget(), CompactPlaybackWidget(), SquarePlaybackWidget())) {
            val root = provider.render(context, state, 140).apply(context, FrameLayout(context))
            val subtitle = root.findViewById<TextView>(R.id.widget_subtitle)
            assertEquals(View.VISIBLE, subtitle.visibility)
            assertEquals("RJ123456 Rainy Night", subtitle.text)

            provider.render(context, state.copy(subtitle = "Live cue line"), 140).reapply(context, root)
            assertEquals(View.VISIBLE, subtitle.visibility)
            assertEquals("Live cue line", subtitle.text)

            provider.render(context, state.copy(subtitle = null), 140).reapply(context, root)
            assertEquals(View.VISIBLE, subtitle.visibility)
            assertEquals("RJ123456 Rainy Night", subtitle.text)

            provider.render(context, state.copy(title = null, subtitle = null, workSubtitle = null), 140)
                .reapply(context, root)
            assertEquals(View.GONE, subtitle.visibility)
        }
    }

    @Test
    fun `unrendered widget layouts default subtitle text to tap to open for picker previews`() {
        for (layoutId in listOf(R.layout.widget_standard, R.layout.widget_compact, R.layout.widget_square)) {
            val inflated = RemoteViews(context.packageName, layoutId).apply(context, FrameLayout(context))
            assertEquals("Tap to open", inflated.findViewById<TextView>(R.id.widget_subtitle).text)
        }
    }

    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    @Config(sdk = [26, 33], qualifiers = "en-rUS-mdpi")
    fun `all covers fill the card behind controls and follow artwork visibility`() {
        val art = Bitmap.createBitmap(480, 320, Bitmap.Config.ARGB_8888)
        art.eraseColor(Color.RED)
        val state = PlaybackWidgetState("s", "Track", "Cue", art, true, true, true)
        val sizes = listOf(
            Triple(SquarePlaybackWidget(), 110, 110),
            Triple(SquarePlaybackWidget(), 120, 220),
            Triple(SquarePlaybackWidget(), 180, 140),
            Triple(StandardPlaybackWidget(), 250, 110),
            Triple(StandardPlaybackWidget(), 340, 140),
            Triple(CompactPlaybackWidget(), 250, 48),
            Triple(CompactPlaybackWidget(), 360, 64)
        )
        for ((provider, width, height) in sizes) {
            val root = provider.render(context, state, height, width).apply(context, FrameLayout(context))
            root.measure(
                View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY)
            )
            root.layout(0, 0, width, height)
            val image = root.findViewById<ImageView>(R.id.widget_art)
            val scrim = root.findViewById<ImageView>(R.id.widget_scrim)
            if (Build.VERSION.SDK_INT >= 31) {
                assertTrue(root.clipToOutline)
                val rootBg = root.background as GradientDrawable
                assertEquals(Color.TRANSPARENT, rootBg.color?.defaultColor)
            } else {
                val bitmap = (image.drawable as BitmapDrawable).bitmap
                assertEquals(Color.TRANSPARENT, bitmap.getPixel(0, 0))
                assertEquals(Color.RED, bitmap.getPixel(width / 2, height / 2))
            }
            assertEquals(ImageView.ScaleType.CENTER_CROP, image.scaleType)
            for (layer in listOf(image, scrim)) {
                assertEquals(View.VISIBLE, layer.visibility)
                assertEquals(width, layer.width)
                assertEquals(height, layer.height)
            }
            assertEquals(Color.WHITE, root.findViewById<TextView>(R.id.widget_title).currentTextColor)
            val controls = root.findViewById<View>(R.id.widget_controls)
            val title = root.findViewById<TextView>(R.id.widget_title)
            assertTrue(title.width > 80)
            when (provider) {
                is SquarePlaybackWidget -> {
                    assertEquals(height - 8, controls.bottom)
                    assertEquals(36, controls.height)
                }
                is CompactPlaybackWidget -> {
                    assertEquals(width - 6, controls.right)
                    assertEquals(120, controls.width)
                    assertEquals(42, controls.height)
                }
                is StandardPlaybackWidget -> {
                    assertEquals(44, controls.height)
                    assertTrue(controls.width >= 120)
                }
            }
            assertFalse(art.isRecycled)
            fun bounds(view: View): List<Int> {
                val xy = IntArray(2)
                view.getLocationInWindow(xy)
                return listOf(xy[0], xy[1], view.width, view.height)
            }
            val original = listOf(title, controls).map(::bounds)
            provider.render(context, state.copy(artwork = null), height, width).reapply(context, root)
            root.measure(
                View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY)
            )
            root.layout(0, 0, width, height)
            assertEquals(original, listOf(title, controls).map(::bounds))
            assertEquals(View.GONE, scrim.visibility)
            assertEquals(context.getColor(R.color.widget_title), title.currentTextColor)
            val fallback = root.findViewById<View>(R.id.widget_art_placeholder)
            assertEquals(View.VISIBLE, fallback.visibility)
            assertEquals(listOf(0, 0, width, height), bounds(fallback))
            assertEquals(View.VISIBLE, root.findViewById<View>(R.id.widget_art_placeholder_icon).visibility)
            provider.render(context, state, height, width).reapply(context, root)
            assertEquals(View.GONE, fallback.visibility)
            assertEquals(View.INVISIBLE, root.findViewById<View>(R.id.widget_art_placeholder_icon).visibility)
        }
    }

    @Test
    fun `square keeps readable transport icons and avoids vertical clipping at large fonts`() {
        val state = PlaybackWidgetState("s", "Track", "Cue", null, true, true, true)
        val provider = SquarePlaybackWidget()
        val normalRoot = provider.render(context, state, 110, 110).apply(context, FrameLayout(context))
        normalRoot.measure(
            View.MeasureSpec.makeMeasureSpec(110, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(110, View.MeasureSpec.EXACTLY)
        )
        normalRoot.layout(0, 0, 110, 110)
        for (id in listOf(R.id.widget_previous, R.id.widget_next)) {
            val button = normalRoot.findViewById<View>(id)
            assertTrue(button.width >= 30)
            assertTrue(button.width - button.paddingLeft - button.paddingRight >= 18)
        }

        val large13 = context.createConfigurationContext(Configuration().apply { fontScale = 1.3f })
        val root13 = provider.render(large13, state, 110, 110).apply(large13, FrameLayout(large13))
        val slot = root13.findViewById<View>(R.id.widget_subtitle_slot)
        assertEquals(View.GONE, slot.visibility)
        RemoteViews(large13.packageName, R.layout.widget_square).apply {
            setTextViewText(R.id.widget_subtitle, "Updated cue")
            setViewVisibility(R.id.widget_subtitle, View.VISIBLE)
        }.reapply(large13, root13)
        assertEquals(View.GONE, slot.visibility)
        provider.render(large13, state, 160, 110).reapply(large13, root13)
        assertEquals(View.VISIBLE, slot.visibility)

        val large20 = context.createConfigurationContext(Configuration().apply { fontScale = 2.0f })
        val root20 = provider.render(large20, state, 110, 110).apply(large20, FrameLayout(large20))
        assertEquals(View.GONE, root20.findViewById<View>(R.id.widget_subtitle_slot).visibility)
        assertEquals(View.GONE, root20.findViewById<View>(R.id.widget_art_placeholder_icon).visibility)
    }

    @Test
    fun `resolveWidgetSize uses orientation-appropriate min and max options`() {
        val options = Bundle().apply {
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 110)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, 180)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 90)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 160)
        }
        val portrait = context.createConfigurationContext(
            Configuration(context.resources.configuration).apply {
                orientation = Configuration.ORIENTATION_PORTRAIT
            }
        )
        val landscape = context.createConfigurationContext(
            Configuration(context.resources.configuration).apply {
                orientation = Configuration.ORIENTATION_LANDSCAPE
            }
        )
        assertEquals(110 to 160, PlaybackWidget.resolveWidgetSize(portrait, options))
        assertEquals(180 to 90, PlaybackWidget.resolveWidgetSize(landscape, options))

        val minOnly = Bundle().apply {
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 120)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 110)
        }
        assertEquals(120 to 110, PlaybackWidget.resolveWidgetSize(portrait, minOnly))
        assertEquals(120 to 110, PlaybackWidget.resolveWidgetSize(landscape, minOnly))
    }
}
