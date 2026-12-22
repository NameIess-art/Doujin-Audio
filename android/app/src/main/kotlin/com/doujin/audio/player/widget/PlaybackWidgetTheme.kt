package com.doujin.audio.player.widget

import android.content.Context
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Color
import android.os.Build
import android.widget.RemoteViews
import com.doujin.audio.R

internal object PlaybackWidgetTheme {
    private const val PREFERENCES = "playback_widget_theme"
    private val roles = listOf("Surface", "Title", "Subtitle", "Primary", "OnPrimary")
    private val optionalRoles = listOf("Border", "Soft")
    private val requiredKeys = listOf("light", "dark").flatMap { prefix -> roles.map { prefix + it } }
    private val optionalKeys = listOf("light", "dark").flatMap { prefix -> optionalRoles.map { prefix + it } }
    private val allKeys = requiredKeys + optionalKeys

    private class CachedTheme(
        val owner: Context,
        val mode: String,
        val night: Boolean,
        val palette: Map<String, Int>
    )

    @Volatile
    private var cachedTheme: CachedTheme? = null

    private fun isNight(context: Context) =
        context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK ==
            Configuration.UI_MODE_NIGHT_YES

    fun palette(colors: Map<*, *>): Map<String, Int> = buildMap {
        for (key in requiredKeys) {
            put(key, requireNotNull(colors[key] as? Int) { "Missing or invalid widget color: $key" })
        }
        for (key in optionalKeys) {
            (colors[key] as? Int)?.let { put(key, it) }
        }
    }

    fun sync(context: Context, mode: String, colors: Map<*, *>) {
        require(mode == "system" || mode == "light" || mode == "dark") { "Invalid themeMode" }
        val palette = palette(colors)
        val appContext = context.applicationContext ?: context
        val night = mode == "system" && Build.VERSION.SDK_INT < 31 && isNight(appContext)
        if (Build.FINGERPRINT == "robolectric") {
            applySync(appContext, mode, night, palette)
            return
        }
        val existing = cachedTheme
        if (existing != null &&
            existing.owner === appContext &&
            existing.mode == mode &&
            existing.night == night &&
            existing.palette == palette
        ) {
            return
        }
        // Validate synchronously above, then offload SharedPreferences XML I/O and
        // widget refresh to the background widget executor.
        PlaybackWidget.executeOffMain {
            applySync(appContext, mode, night, palette)
        }
    }

    private fun applySync(
        appContext: Context,
        mode: String,
        night: Boolean,
        palette: Map<String, Int>
    ) {
        // The launcher can recreate RemoteViews when the Flutter engine is no longer running.
        val preferences = appContext.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
        val old = preferences.all
        cachedTheme = CachedTheme(appContext, mode, night, palette)
        if (old["mode"] == mode && old["night"] == night && allKeys.all { old[it] == palette[it] }) return
        val editor = preferences.edit().putString("mode", mode).putBoolean("night", night)
        for (key in allKeys) {
            val value = palette[key]
            if (value != null) editor.putInt(key, value) else editor.remove(key)
        }
        editor.apply()
        PlaybackWidget.refresh(appContext, PlaybackWidget.controller()?.widgetState)
    }

    fun apply(context: Context, views: RemoteViews, cover: Map<String, Int>?) {
        val appContext = context.applicationContext ?: context
        val cached = cachedTheme?.takeIf { it.owner === appContext }
        val mode: String
        val colors: Map<*, *>
        if (cached != null) {
            mode = cached.mode
            colors = cover ?: cached.palette
        } else {
            val saved = appContext.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).all
            mode = saved["mode"] as? String ?: return
            colors = cover ?: saved
        }
        if (requiredKeys.any { colors[it] !is Int }) return
        val dark = mode == "dark" || (mode == "system" && isNight(context))
        fun applyRole(id: Int, role: String, method: String = "setColorFilter", required: Boolean = true) {
            val dayColor = colors["light$role"] as? Int
            val nightColor = colors["dark$role"] as? Int
            if (dayColor == null || nightColor == null) {
                if (required) return
                return
            }
            if (Build.VERSION.SDK_INT >= 31 && mode == "system") {
                views.setColorInt(id, method, dayColor, nightColor)
            } else {
                views.setInt(id, method, if (dark) nightColor else dayColor)
            }
        }
        fun applyTranslucentBorder() {
            val dayColor = colors["lightBorder"] as? Int ?: return
            val nightColor = colors["darkBorder"] as? Int ?: return
            views.setImageViewResource(R.id.widget_border, R.drawable.widget_card_border_tintable)
            if (Build.VERSION.SDK_INT >= 31) {
                if (mode == "system") {
                    views.setColorStateList(
                        R.id.widget_border,
                        "setImageTintList",
                        ColorStateList.valueOf(dayColor),
                        ColorStateList.valueOf(nightColor)
                    )
                } else {
                    views.setColorStateList(
                        R.id.widget_border,
                        "setImageTintList",
                        ColorStateList.valueOf(if (dark) nightColor else dayColor)
                    )
                }
            } else {
                val color = if (dark) nightColor else dayColor
                views.setInt(R.id.widget_border, "setColorFilter", color or 0xFF000000.toInt())
                views.setInt(R.id.widget_border, "setImageAlpha", Color.alpha(color))
            }
        }
        applyRole(R.id.widget_background, "Surface")
        applyTranslucentBorder()
        applyRole(R.id.widget_art_placeholder_bg, "Soft", required = false)
        applyRole(R.id.widget_art_placeholder_icon, "Primary")
        applyRole(R.id.widget_title, "Title", "setTextColor")
        applyRole(R.id.widget_subtitle, "Subtitle", "setTextColor")
        // Keep secondary transport icons neutral so the filled primary play button leads visual hierarchy.
        applyRole(R.id.widget_previous, "Title")
        applyRole(R.id.widget_next, "Title")
        applyRole(R.id.widget_toggle_background, "Primary")
        applyRole(R.id.widget_toggle, "OnPrimary")
    }
}
