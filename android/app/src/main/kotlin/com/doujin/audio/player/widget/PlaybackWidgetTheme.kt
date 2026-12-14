package com.doujin.audio.player.widget

import android.content.Context
import android.content.res.Configuration
import android.os.Build
import android.widget.RemoteViews
import com.doujin.audio.R
import com.doujin.audio.player.service.NativePlaybackService

internal object PlaybackWidgetTheme {
    private const val PREFERENCES = "playback_widget_theme"
    private val roles = listOf("Surface", "Title", "Subtitle", "Primary", "OnPrimary")
    private val optionalRoles = listOf("Border", "Soft")
    private val requiredKeys = listOf("light", "dark").flatMap { prefix -> roles.map { prefix + it } }
    private val optionalKeys = listOf("light", "dark").flatMap { prefix -> optionalRoles.map { prefix + it } }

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
        // The launcher can recreate RemoteViews when the Flutter engine is no longer running.
        val preferences = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
        val old = preferences.all
        val night = mode == "system" && Build.VERSION.SDK_INT < 31 && isNight(context)
        val allKeys = requiredKeys + optionalKeys
        if (old["mode"] == mode && old["night"] == night && allKeys.all { old[it] == palette[it] }) return
        val editor = preferences.edit().putString("mode", mode).putBoolean("night", night)
        for (key in allKeys) {
            val value = palette[key]
            if (value != null) editor.putInt(key, value) else editor.remove(key)
        }
        editor.apply()
        PlaybackWidget.refresh(context, NativePlaybackService.controller()?.widgetState)
    }

    fun apply(context: Context, views: RemoteViews, cover: Map<String, Int>?) {
        val saved = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).all
        val mode = saved["mode"] as? String ?: return
        val colors = cover ?: saved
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
        applyRole(R.id.widget_background, "Surface")
        applyRole(R.id.widget_border, "Border", required = false)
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
