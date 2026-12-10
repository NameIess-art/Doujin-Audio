package com.doujin.audio.player.recovery

import android.content.Context
import android.net.wifi.WifiManager
import android.os.PowerManager
import android.os.SystemClock

/**
 * Bridges short gaps where ExoPlayer temporarily lacks its own WakeLock/WifiLock
 * (STATE_IDLE during recoverable error backoff, player rebuild, async restore,
 * and two-phase playback start) without duplicating ExoPlayer's lock during
 * steady STATE_READY/STATE_BUFFERING playback.
 */
internal class NativePlaybackWakeLockController(
    context: Context,
    private val logInfo: (String) -> Unit,
    private val logWarn: (String, Throwable) -> Unit,
    private val elapsedRealtimeMs: () -> Long = SystemClock::elapsedRealtime
) {
    private val appContext = context.applicationContext ?: context
    private val cpuWakeLock: PowerManager.WakeLock? by lazy {
        (appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager)
            ?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, CPU_WAKE_LOCK_TAG)
            ?.apply { setReferenceCounted(false) }
    }
    private val wifiLock: WifiManager.WifiLock? by lazy {
        // Avoid WIFI_MODE_FULL_LOW_LATENCY for buffered audio: it is intended for
        // real-time gaming/VoIP and raises OEM background power-anomaly heuristics.
        @Suppress("DEPRECATION")
        val mode = WifiManager.WIFI_MODE_FULL_HIGH_PERF
        (appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager)
            ?.createWifiLock(mode, WIFI_WAKE_LOCK_TAG)
            ?.apply { setReferenceCounted(false) }
    }

    var isCpuWakeHeld: Boolean = false
        private set
    var isWifiWakeHeld: Boolean = false
        private set
    private var cpuAcquiredAtElapsedMs: Long = Long.MIN_VALUE

    fun sync(keepCpuAwake: Boolean, keepWifiAwake: Boolean) {
        val targetWifi = keepCpuAwake && keepWifiAwake
        if (keepCpuAwake) {
            val nowMs = elapsedRealtimeMs()
            val needsRefresh = !isCpuWakeHeld ||
                cpuWakeLock?.isHeld != true ||
                nowMs - cpuAcquiredAtElapsedMs >= CPU_WAKE_LOCK_REFRESH_INTERVAL_MS
            if (needsRefresh) {
                val wasHeld = isCpuWakeHeld
                if (acquireCpu(nowMs)) {
                    isCpuWakeHeld = true
                    if (!wasHeld) logInfo("playback_wakelock_acquired")
                } else {
                    isCpuWakeHeld = false
                }
            }
        } else if (isCpuWakeHeld) {
            isCpuWakeHeld = false
            cpuAcquiredAtElapsedMs = Long.MIN_VALUE
            releaseCpu()
            logInfo("playback_wakelock_released")
        }

        if (targetWifi && !isWifiWakeHeld) {
            if (acquireWifi()) {
                isWifiWakeHeld = true
                logInfo("playback_wifi_lock_acquired")
            }
        } else if (!targetWifi && isWifiWakeHeld) {
            isWifiWakeHeld = false
            releaseWifi()
            logInfo("playback_wifi_lock_released")
        }
    }

    fun releaseAll(reason: String) {
        val hadLocks = isCpuWakeHeld || isWifiWakeHeld
        isWifiWakeHeld = false
        isCpuWakeHeld = false
        cpuAcquiredAtElapsedMs = Long.MIN_VALUE
        releaseWifi()
        releaseCpu()
        if (hadLocks) {
            logInfo("playback_wakelocks_cleared reason=$reason")
        }
    }

    private fun acquireCpu(nowMs: Long): Boolean {
        val lock = cpuWakeLock ?: return false
        return try {
            lock.acquire(CPU_WAKE_LOCK_TIMEOUT_MS)
            if (lock.isHeld) {
                cpuAcquiredAtElapsedMs = nowMs
                true
            } else {
                false
            }
        } catch (error: RuntimeException) {
            logWarn("playback_cpu_wakelock_acquire_failed", error)
            false
        }
    }

    private fun releaseCpu() {
        val lock = cpuWakeLock ?: return
        try {
            if (lock.isHeld) lock.release()
        } catch (error: RuntimeException) {
            logWarn("playback_cpu_wakelock_release_failed", error)
        }
    }

    private fun acquireWifi(): Boolean {
        val lock = wifiLock ?: return false
        return try {
            if (!lock.isHeld) lock.acquire()
            lock.isHeld
        } catch (error: RuntimeException) {
            logWarn("playback_wifi_lock_acquire_failed", error)
            false
        }
    }

    private fun releaseWifi() {
        val lock = wifiLock ?: return
        try {
            if (lock.isHeld) lock.release()
        } catch (error: RuntimeException) {
            logWarn("playback_wifi_lock_release_failed", error)
        }
    }

    private companion object {
        const val CPU_WAKE_LOCK_TAG = "DoujinAudio:PlaybackKeepAlive"
        const val WIFI_WAKE_LOCK_TAG = "DoujinAudio:PlaybackNetworkKeepAlive"
        // Covers the full 10-minute recovery window with margin while preventing
        // an unbounded wakelock leak if the process is abruptly suspended.
        const val CPU_WAKE_LOCK_TIMEOUT_MS = 12 * 60 * 1000L
        const val CPU_WAKE_LOCK_REFRESH_INTERVAL_MS = 5 * 60 * 1000L
    }
}
