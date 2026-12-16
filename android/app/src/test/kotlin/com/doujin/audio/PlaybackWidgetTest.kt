package com.doujin.audio

import android.content.Context
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.PorterDuffColorFilter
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

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], qualifiers = "en-rUS-mdpi")
class PlaybackWidgetTest {
    private val context: Context get() = RuntimeEnvironment.getApplication()

    @Test
    fun `standard keeps readable transport icons at minimum width and grows the cover with space`() {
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
            assertTrue(cover.width >= if (width == 230) 76 else 108)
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
        for (provider in listOf(StandardPlaybackWidget(), CompactPlaybackWidget(), SquarePlaybackWidget())) {
            PlaybackWidgetTheme.sync(context, "system", palette)
            val root = provider.render(context, paused, 140).apply(context, FrameLayout(context))
            fun checkColors(prefix: String) {
                assertEquals(palette[prefix + "Title"], root.findViewById<TextView>(R.id.widget_title).currentTextColor)
                assertEquals(palette[prefix + "Subtitle"], root.findViewById<TextView>(R.id.widget_subtitle).currentTextColor)
                fun tint(id: Int) = shadowOf(
                    root.findViewById<ImageView>(id).colorFilter as PorterDuffColorFilter
                ).color
                assertEquals(palette[prefix + "Surface"], tint(R.id.widget_background))
                assertEquals(palette[prefix + "Border"], tint(R.id.widget_border))
                assertEquals(palette[prefix + "Soft"], tint(R.id.widget_art_placeholder_bg))
                assertEquals(palette[prefix + "Primary"], tint(R.id.widget_art_placeholder_icon))
                assertEquals(palette[prefix + "Primary"], tint(R.id.widget_toggle_background))
                assertEquals(palette[prefix + "Title"], tint(R.id.widget_previous))
                assertEquals(palette[prefix + "Title"], tint(R.id.widget_next))
                assertEquals(palette[prefix + "OnPrimary"], tint(R.id.widget_toggle))
            }
            checkColors("dark")
            val artwork = palette + ("darkTitle" to 0xff85e1ff.toInt())
            provider.render(context, paused.copy(coverColors = artwork), 140).reapply(context, root)
            assertEquals(artwork["darkTitle"], root.findViewById<TextView>(R.id.widget_title).currentTextColor)
            provider.render(context, paused, 140).reapply(context, root)
            checkColors("dark")
            PlaybackWidgetTheme.sync(context, "light", palette)
            provider.render(context, paused.copy(playing = true), 140).reapply(context, root)
            checkColors("light")
            PlaybackWidgetTheme.sync(context, "dark", palette)
            provider.render(context, null, 140).reapply(context, root)
            checkColors("dark")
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
    fun `covers use a four by three center crop without recycling notification artwork`() {
        for ((width, height) in listOf(640 to 480, 600 to 600, 320 to 800, 960 to 360)) {
            val source = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            val cover = PlaybackWidget.roundedCover(source, 384)
            assertEquals(cover.width * 3, cover.height * 4)
            assertTrue(cover.width <= 384)
            assertFalse(source.isRecycled)
        }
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
            assertEquals(live.title, title.text)
            assertEquals("Pause", toggle.contentDescription)
            assertTrue(toggle.height >= 36)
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
}
