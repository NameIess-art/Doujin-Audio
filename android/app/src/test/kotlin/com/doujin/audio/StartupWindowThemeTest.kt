package com.doujin.audio

import android.content.res.Configuration
import android.util.TypedValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class StartupWindowThemeTest {
    @Test
    fun `surface colors follow accent preset in light and dark modes`() {
        assertEquals(
            0xFFF5FFF9.toInt(),
            StartupWindowTheme.surfaceColor("teal", dark = false)
        )
        assertEquals(
            0xFF101513.toInt(),
            StartupWindowTheme.surfaceColor("teal", dark = true)
        )
        assertEquals(
            0xFFFAF8FF.toInt(),
            StartupWindowTheme.surfaceColor("purple", dark = false)
        )
        assertEquals(
            0xFF131117.toInt(),
            StartupWindowTheme.surfaceColor("purple", dark = true)
        )
        assertEquals(
            0xFFF7F8FA.toInt(),
            StartupWindowTheme.surfaceColor("monochrome", dark = false)
        )
        assertEquals(
            0xFF121315.toInt(),
            StartupWindowTheme.surfaceColor("monochrome", dark = true)
        )
        assertEquals(
            0xFF000000.toInt(),
            StartupWindowTheme.surfaceColor("monochrome", dark = true, pureBlack = true)
        )
        assertEquals(
            0xFFF7F9FF.toInt(),
            StartupWindowTheme.surfaceColor("blue", dark = false)
        )
        assertEquals(
            0xFF101218.toInt(),
            StartupWindowTheme.surfaceColor("blue", dark = true)
        )
        assertEquals(
            0xFF000000.toInt(),
            StartupWindowTheme.surfaceColor("blue", dark = true, pureBlack = true)
        )
        assertEquals(
            0xFFF7F9FF.toInt(),
            StartupWindowTheme.surfaceColor("blue", dark = false, pureBlack = true)
        )
    }

    @Test
    fun `unknown accent falls back to the default rose surface`() {
        assertEquals(
            0xFFFFF8F8.toInt(),
            StartupWindowTheme.surfaceColor("unknown", dark = false)
        )
        assertEquals(
            0xFF141112.toInt(),
            StartupWindowTheme.surfaceColor("unknown", dark = true)
        )
    }

    @Test
    fun `splash theme maps correctly for presets and appearance modes`() {
        assertEquals(
            R.style.LaunchTheme_Mint,
            StartupWindowTheme.splashThemeResId("mint", "system")
        )
        assertEquals(
            R.style.LaunchTheme_Mint_Light,
            StartupWindowTheme.splashThemeResId("mint", "light")
        )
        assertEquals(
            R.style.LaunchTheme_Mint_Dark,
            StartupWindowTheme.splashThemeResId("mint", "dark")
        )
        assertEquals(
            R.style.LaunchTheme_Blue_Light,
            StartupWindowTheme.splashThemeResId("sky", "light")
        )
        assertEquals(
            R.style.LaunchTheme_Amber_Dark,
            StartupWindowTheme.splashThemeResId("peach", "dark")
        )
        assertEquals(
            R.style.LaunchTheme_Gray,
            StartupWindowTheme.splashThemeResId("gray", "system")
        )
        assertEquals(
            R.style.LaunchTheme_Gray,
            StartupWindowTheme.splashThemeResId("monochrome", "system")
        )
        assertEquals(
            R.style.LaunchTheme_Amber_Dark,
            StartupWindowTheme.splashThemeResId("yellow", "dark")
        )
        assertEquals(
            R.style.LaunchTheme_Lavender_Light,
            StartupWindowTheme.splashThemeResId("purple", "light")
        )
        assertEquals(
            R.style.LaunchTheme_Rose,
            StartupWindowTheme.splashThemeResId("unknown", "system")
        )
        assertEquals(
            R.style.LaunchTheme_PureBlack,
            StartupWindowTheme.splashThemeResId("mint", "dark", pureBlack = true)
        )
        assertEquals(
            R.style.LaunchTheme_Mint_PureBlack,
            StartupWindowTheme.splashThemeResId("mint", "system", pureBlack = true)
        )
        assertEquals(
            R.style.LaunchTheme_Mint_Light,
            StartupWindowTheme.splashThemeResId("mint", "light", pureBlack = true)
        )
    }

    @Test
    fun `system pure black splash theme resolves light surface in day mode and black in night mode`() {
        val baseContext = RuntimeEnvironment.getApplication()

        fun resolveSplashBackground(nightModeFlag: Int): Int {
            val config = Configuration(baseContext.resources.configuration).apply {
                uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or nightModeFlag
            }
            val themed = baseContext.createConfigurationContext(config)
            val theme = themed.resources.newTheme()
            theme.applyStyle(R.style.LaunchTheme_Mint_PureBlack, true)
            val value = TypedValue()
            assertTrue(theme.resolveAttribute(android.R.attr.windowSplashScreenBackground, value, true))
            return value.data
        }

        assertEquals(
            StartupWindowTheme.surfaceColor("mint", dark = false, pureBlack = true),
            resolveSplashBackground(Configuration.UI_MODE_NIGHT_NO)
        )
        assertEquals(
            0xFF000000.toInt(),
            resolveSplashBackground(Configuration.UI_MODE_NIGHT_YES)
        )
    }

    @Test
    @Config(sdk = [29])
    fun `pre api 31 launch themes set windowLightStatusBar matching day and night surfaces`() {
        val baseContext = RuntimeEnvironment.getApplication()

        fun resolveLightStatusBar(styleRes: Int, nightModeFlag: Int): Boolean {
            val config = Configuration(baseContext.resources.configuration).apply {
                uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or nightModeFlag
            }
            val themed = baseContext.createConfigurationContext(config)
            val theme = themed.resources.newTheme()
            theme.applyStyle(styleRes, true)
            val value = TypedValue()
            assertTrue(theme.resolveAttribute(android.R.attr.windowLightStatusBar, value, true))
            return value.data != 0
        }

        assertTrue(resolveLightStatusBar(R.style.LaunchTheme_Mint_Light, Configuration.UI_MODE_NIGHT_YES))
        assertTrue(!resolveLightStatusBar(R.style.LaunchTheme_Mint_Dark, Configuration.UI_MODE_NIGHT_NO))
        assertTrue(resolveLightStatusBar(R.style.LaunchTheme_Mint_PureBlack, Configuration.UI_MODE_NIGHT_NO))
        assertTrue(!resolveLightStatusBar(R.style.LaunchTheme_Mint_PureBlack, Configuration.UI_MODE_NIGHT_YES))
        assertTrue(!resolveLightStatusBar(R.style.LaunchTheme_PureBlack, Configuration.UI_MODE_NIGHT_NO))
    }

    @Test
    @Config(sdk = [27, 29])
    fun `api 27 to 30 launch themes set windowLightNavigationBar matching day and night surfaces`() {
        val baseContext = RuntimeEnvironment.getApplication()

        fun resolveLightNavigationBar(styleRes: Int, nightModeFlag: Int): Boolean {
            val config = Configuration(baseContext.resources.configuration).apply {
                uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or nightModeFlag
            }
            val themed = baseContext.createConfigurationContext(config)
            val theme = themed.resources.newTheme()
            theme.applyStyle(styleRes, true)
            val value = TypedValue()
            assertTrue(theme.resolveAttribute(android.R.attr.windowLightNavigationBar, value, true))
            return value.data != 0
        }

        assertTrue(resolveLightNavigationBar(R.style.LaunchTheme_Rose, Configuration.UI_MODE_NIGHT_NO))
        assertTrue(!resolveLightNavigationBar(R.style.LaunchTheme_Rose, Configuration.UI_MODE_NIGHT_YES))
        assertTrue(resolveLightNavigationBar(R.style.LaunchTheme_Mint_Light, Configuration.UI_MODE_NIGHT_YES))
        assertTrue(!resolveLightNavigationBar(R.style.LaunchTheme_Mint_Dark, Configuration.UI_MODE_NIGHT_NO))
        assertTrue(resolveLightNavigationBar(R.style.LaunchTheme_Mint_PureBlack, Configuration.UI_MODE_NIGHT_NO))
        assertTrue(!resolveLightNavigationBar(R.style.LaunchTheme_Mint_PureBlack, Configuration.UI_MODE_NIGHT_YES))
    }

    @Test
    @Config(sdk = [33])
    fun `api 31 plus launch themes disable system bar contrast scrims in day and night modes`() {
        val baseContext = RuntimeEnvironment.getApplication()

        fun assertContrastDisabled(styleRes: Int, nightModeFlag: Int) {
            val config = Configuration(baseContext.resources.configuration).apply {
                uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or nightModeFlag
            }
            val themed = baseContext.createConfigurationContext(config)
            val theme = themed.resources.newTheme()
            theme.applyStyle(styleRes, true)
            val navContrast = TypedValue()
            assertTrue(theme.resolveAttribute(android.R.attr.enforceNavigationBarContrast, navContrast, true))
            assertEquals(0, navContrast.data)
            val statusContrast = TypedValue()
            assertTrue(theme.resolveAttribute(android.R.attr.enforceStatusBarContrast, statusContrast, true))
            assertEquals(0, statusContrast.data)
        }

        for (style in listOf(
            R.style.LaunchTheme_Rose,
            R.style.LaunchTheme_Mint_Light,
            R.style.LaunchTheme_Mint_Dark,
            R.style.LaunchTheme_Mint_PureBlack,
            R.style.LaunchTheme_PureBlack
        )) {
            assertContrastDisabled(style, Configuration.UI_MODE_NIGHT_NO)
            assertContrastDisabled(style, Configuration.UI_MODE_NIGHT_YES)
        }
    }
}
