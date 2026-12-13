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
    private val keys = listOf("light", "dark").flatMap { prefix -> roles.map { prefix + it } }

    private fun isNight(context: Context) =
        context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK ==
            Configuration.UI_MODE_NIGHT_YES

    fun palette(colors: Map<*, *>): Map<String, Int> = keys.associateWith { key ->
        requireNotNull(colors[key] as? Int) { "Missing or invalid widget color: $key" }
    }

    fun sync(context: Context, mode: String, colors: Map<*, *>) {
        require(mode == "system" || mode == "light" || mode == "dark") { "Invalid themeMode" }
        val palette = palette(colors)
        // The launcher can recreate RemoteViews when the Flutter engine is no longer running.
        val preferences = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
        val old = preferences.all
        val night = mode == "system" && Build.VERSION.SDK_INT < 31 && isNight(context)
        if (old["mode"] == mode && old["night"] == night && palette.all { old[it.key] == it.value }) return
        val editor = preferences.edit().putString("mode", mode).putBoolean("night", night)
        palette.forEach { (key, value) -> editor.putInt(key, value) }
        editor.apply()
        PlaybackWidget.refresh(context, NativePlaybackService.controller()?.widgetState)
    }

    fun apply(context: Context, views: RemoteViews, cover: Map<String, Int>?) {
        val saved = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).all
        val mode = saved["mode"] as? String ?: return
        val colors = cover ?: saved
        if (keys.any { colors[it] !is Int }) return
        val dark = mode == "dark" || (mode == "system" && isNight(context))
        fun color(id: Int, role: String, method: String = "setColorFilter") {
            val dayColor = colors["light$role"] as Int
            val nightColor = colors["dark$role"] as Int
            if (Build.VERSION.SDK_INT >= 31 && mode == "system") {
                views.setColorInt(id, method, dayColor, nightColor)
            } else {
                views.setInt(id, method, if (dark) nightColor else dayColor)
            }
        }
        color(R.id.widget_background, "Surface")
        color(R.id.widget_title, "Title", "setTextColor")
        color(R.id.widget_subtitle, "Subtitle", "setTextColor")
        color(R.id.widget_previous, "Primary")
        color(R.id.widget_next, "Primary")
        color(R.id.widget_toggle_background, "Primary")
        color(R.id.widget_toggle, "OnPrimary")
    }
}
