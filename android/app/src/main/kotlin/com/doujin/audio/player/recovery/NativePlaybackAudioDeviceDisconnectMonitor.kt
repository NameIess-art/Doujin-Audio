package com.doujin.audio.player.recovery

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.MediaRouter
import android.os.Build
import androidx.core.content.ContextCompat

internal fun isHeadphoneRoute(types: List<Int>, selectedBluetooth: () -> Boolean = { false }): Boolean {
    // Some Android 13+ devices return no media devices even with A2DP selected.
    if (types.isEmpty()) return selectedBluetooth()
    return types.all {
        when (it) {
            AudioDeviceInfo.TYPE_WIRED_HEADSET, AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
            AudioDeviceInfo.TYPE_USB_HEADSET, AudioDeviceInfo.TYPE_HEARING_AID,
            // Android groups classic Bluetooth headphones and speakers under A2DP.
            AudioDeviceInfo.TYPE_BLE_HEADSET, AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
            AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> true
            else -> false
        }
    }
}

internal fun hasBluetoothMediaOutput(types: List<Int>): Boolean = types.any {
    when (it) {
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, AudioDeviceInfo.TYPE_HEARING_AID,
        AudioDeviceInfo.TYPE_BLE_HEADSET -> true
        else -> false
    }
}

internal class NativePlaybackAudioDeviceDisconnectMonitor(
    private val context: Context,
    private val onRouteChanged: () -> Unit,
    private val onDisconnected: () -> Unit
) {
    private val audio by lazy { context.getSystemService(AudioManager::class.java) }
    private val router by lazy { context.getSystemService(MediaRouter::class.java) }
    private val mediaAttributes by lazy {
        AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build()
    }
    private val devices = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>) = onRouteChanged()
        override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>) = onRouteChanged()
    }
    private val routes = object : MediaRouter.SimpleCallback() {
        override fun onRouteSelected(router: MediaRouter, type: Int, info: MediaRouter.RouteInfo) =
            onRouteChanged()
        override fun onRouteChanged(router: MediaRouter, info: MediaRouter.RouteInfo) = onRouteChanged()
    }
    private var watchingRoutes = false

    fun watchHeadphones(enabled: Boolean) {
        if (watchingRoutes == enabled) return
        watchingRoutes = enabled
        if (enabled) {
            audio?.registerAudioDeviceCallback(devices, null)
            router?.addCallback(MediaRouter.ROUTE_TYPE_LIVE_AUDIO, routes)
        } else {
            audio?.unregisterAudioDeviceCallback(devices)
            router?.removeCallback(routes)
        }
    }

    fun hasHeadphoneRoute(): Boolean {
        val manager = audio ?: return false
        return try {
            if (Build.VERSION.SDK_INT >= 33) {
                isHeadphoneRoute(manager.getAudioDevicesForAttributes(mediaAttributes).map { it.type }) {
                    hasSelectedHeadphones(manager, allowDefaultRoute = false)
                }
            } else {
                hasSelectedHeadphones(manager, allowDefaultRoute = true)
            }
        } catch (_: SecurityException) {
            false
        }
    }

    private fun hasSelectedHeadphones(manager: AudioManager, allowDefaultRoute: Boolean): Boolean {
        val route = router?.getSelectedRoute(MediaRouter.ROUTE_TYPE_LIVE_AUDIO) ?: return false
        if (route.playbackType != MediaRouter.RouteInfo.PLAYBACK_TYPE_LOCAL) return false
        val bluetooth = route.deviceType == MediaRouter.RouteInfo.DEVICE_TYPE_BLUETOOTH
        if (!bluetooth && (!allowDefaultRoute || route != router?.defaultRoute)) return false
        val outputs = manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        if (bluetooth) return hasBluetoothMediaOutput(outputs.map { it.type })
        // Before API 33 the default local route groups wired outputs and the speaker.
        return outputs.any {
            it.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                it.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
                it.type == AudioDeviceInfo.TYPE_USB_HEADSET
        }
    }

    private var registered = false
    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) onDisconnected()
        }
    }

    fun start() {
        if (registered) return
        ContextCompat.registerReceiver(
            context,
            receiver,
            IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
            ContextCompat.RECEIVER_NOT_EXPORTED
        )
        registered = true
    }

    fun shutdown() {
        watchHeadphones(false)
        if (!registered) return
        context.unregisterReceiver(receiver)
        registered = false
    }
}
