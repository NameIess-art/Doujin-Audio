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

    fun apply(context: Context, views: RemoteViews, cover: Map<String, Int>?, hasArtwork: Boolean = false) {
        fun applyArtworkInk() {
            val ink = context.getColor(R.color.widget_ink)
            val inkMuted = context.getColor(R.color.widget_ink_muted)
            views.setTextColor(R.id.widget_title, ink)
            views.setTextColor(R.id.widget_subtitle, inkMuted)
            if (Build.VERSION.SDK_INT >= 31) {
                val inkTint = ColorStateList.valueOf(ink)
                views.setColorStateList(R.id.widget_previous, "setImageTintList", inkTint)
                views.setColorStateList(R.id.widget_next, "setImageTintList", inkTint)
            } else {
                views.setInt(R.id.widget_previous, "setColorFilter", ink)
                views.setInt(R.id.widget_next, "setColorFilter", ink)
            }
        }
        fun applyDefaultSurfaceInk() {
            if (Build.VERSION.SDK_INT >= 31) {
                views.setColor(R.id.widget_title, "setTextColor", R.color.widget_title)
                views.setColor(R.id.widget_subtitle, "setTextColor", R.color.widget_subtitle)
                views.setColorStateList(R.id.widget_previous, "setImageTintList", R.color.widget_title)
                views.setColorStateList(R.id.widget_next, "setImageTintList", R.color.widget_title)
            } else {
                val titleColor = context.getColor(R.color.widget_title)
                val subtitleColor = context.getColor(R.color.widget_subtitle)
                views.setTextColor(R.id.widget_title, titleColor)
                views.setTextColor(R.id.widget_subtitle, subtitleColor)
                views.setInt(R.id.widget_previous, "setColorFilter", titleColor)
                views.setInt(R.id.widget_next, "setColorFilter", titleColor)
            }
        }
        if (hasArtwork) {
            applyArtworkInk()
        }
        val appContext = context.applicationContext ?: context
        val cached = cachedTheme?.takeIf { it.owner === appContext }
        val mode: String
        val colors: Map<*, *>
        if (cached != null) {
            mode = cached.mode
            colors = cover ?: cached.palette
        } else {
            val saved = appContext.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).all
            val savedMode = saved["mode"] as? String
            if (savedMode == null) {
                if (!hasArtwork) applyDefaultSurfaceInk()
                return
            }
            mode = savedMode
            colors = cover ?: saved
        }
        if (requiredKeys.any { colors[it] !is Int }) {
            if (!hasArtwork) applyDefaultSurfaceInk()
            return
        }
        val dark = mode == "dark" || (mode == "system" && isNight(context))
        fun applyRole(id: Int, role: String) {
            val dayColor = colors["light$role"] as? Int
            val nightColor = colors["dark$role"] as? Int
            if (dayColor == null || nightColor == null) return
            if (Build.VERSION.SDK_INT >= 31 && mode == "system") {
                views.setColorInt(id, "setColorFilter", dayColor, nightColor)
            } else {
                views.setInt(id, "setColorFilter", if (dark) nightColor else dayColor)
            }
        }
        fun applyTextRole(id: Int, role: String) {
            val dayColor = colors["light$role"] as? Int ?: return
            val nightColor = colors["dark$role"] as? Int ?: return
            if (Build.VERSION.SDK_INT >= 31 && mode == "system") {
                views.setColorInt(id, "setTextColor", dayColor, nightColor)
            } else {
                views.setTextColor(id, if (dark) nightColor else dayColor)
            }
        }
        fun applyIconTintRole(id: Int, role: String) {
            val dayColor = colors["light$role"] as? Int ?: return
            val nightColor = colors["dark$role"] as? Int ?: return
            if (Build.VERSION.SDK_INT >= 31) {
                if (mode == "system") {
                    views.setColorStateList(
                        id,
                        "setImageTintList",
                        ColorStateList.valueOf(dayColor),
                        ColorStateList.valueOf(nightColor)
                    )
                } else {
                    views.setColorStateList(
                        id,
                        "setImageTintList",
                        ColorStateList.valueOf(if (dark) nightColor else dayColor)
                    )
                }
            } else {
                views.setInt(id, "setColorFilter", if (dark) nightColor else dayColor)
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
        applyRole(R.id.widget_art_placeholder, "Soft")
        applyRole(R.id.widget_art_placeholder_icon, "Primary")
        applyRole(R.id.widget_toggle_background, "Primary")
        applyRole(R.id.widget_toggle, "OnPrimary")
        if (!hasArtwork) {
            applyTextRole(R.id.widget_title, "Title")
            applyTextRole(R.id.widget_subtitle, "Subtitle")
            applyIconTintRole(R.id.widget_previous, "Title")
            applyIconTintRole(R.id.widget_next, "Title")
        }
    }
}
