package com.doujin.audio.player.service

internal interface NativePlaybackForegroundEnvironment {
    fun postDelayed(runnable: Runnable, delayMs: Long)
    fun remove(runnable: Runnable)
}

internal interface NativePlaybackForegroundHost {
    val hasPlaybackToKeepAlive: Boolean
    val playbackSuspended: Boolean
    val hasActiveUiListeners: Boolean get() = false
    val hasPausedNotification: Boolean get() = false

    fun playbackSignature(): String?
    fun pausedNotificationSignature(): String? = null
    fun onActiveSync()
    fun onSyncStateChanged() {}

    fun onIdleStop()

    /**
     * Whether the foreground notification is still posted. Used to avoid
     * rebuilding it on every watchdog tick.
     *
     * Only an explicit `false` triggers a rebuild. `null` means "not
     * answerable" when the platform query failed and must not force a re-post.
     */
    fun isForegroundNotificationPosted(): Boolean?
    fun startPlaybackForeground()
    fun updatePlaybackForeground() = startPlaybackForeground()
    fun startBootstrapForeground()
    fun demoteToPausedNotification(wasStarted: Boolean) {
        stopForeground(wasStarted)
    }
    fun updatePausedNotification() {}
    fun stopForeground(wasStarted: Boolean)
    fun logInfo(message: String)
    fun logWarn(message: String, error: Throwable)
}

internal enum class NativePlaybackForegroundStartResult {
    STARTED,
    ALREADY_STARTED,
    SKIPPED,
    FAILED;

    val playbackAllowed: Boolean get() = this == STARTED || this == ALREADY_STARTED
}

internal class NativePlaybackForegroundCoordinator(
    private val host: NativePlaybackForegroundHost,
    private val environment: NativePlaybackForegroundEnvironment,
    private val watchdogIntervalMs: Long,
    private val idleGracePeriodMs: Long = 0L
) {
    var isStarted: Boolean = false
        private set

    private var signature: String? = null
    private var pausedSignature: String? = null
    private var idleStopScheduled = false
    private var idleStopDelayMs = -1L
    private var idleGraceStopScheduled = false
    private var watchdogScheduled = false
    private val pendingPlaybackStarts = linkedMapOf<String, Runnable>()
    val hasPendingPlaybackStarts: Boolean get() = pendingPlaybackStarts.isNotEmpty()
    fun isHoldingPlaybackStart(sessionId: String): Boolean = pendingPlaybackStarts.containsKey(sessionId)

    fun holdPlaybackStart(sessionId: String) {
        settlePlaybackStart(sessionId)
        lateinit var expiry: Runnable
        expiry = Runnable {
            if (pendingPlaybackStarts[sessionId] !== expiry) return@Runnable
            pendingPlaybackStarts.remove(sessionId)
            sync()
        }
        pendingPlaybackStarts[sessionId] = expiry
        cancelIdleStop()
        environment.postDelayed(expiry, 5_000L)
    }

    fun settlePlaybackStart(sessionId: String) {
        pendingPlaybackStarts.remove(sessionId)?.let(environment::remove)
    }

    private val idleStop = Runnable {
        idleStopScheduled = false
        idleStopDelayMs = -1L
        if (!host.hasPlaybackToKeepAlive) host.onIdleStop()
    }

    private val idleGraceStopForeground = Runnable {
        idleGraceStopScheduled = false
        if (!host.hasPlaybackToKeepAlive && isStarted) {
            stopWatchdog()
            if (host.hasPausedNotification) {
                host.logInfo("demote_foreground_paused reason=idle_grace wasStarted=true")
                host.demoteToPausedNotification(wasStarted = true)
                pausedSignature = host.pausedNotificationSignature()
            } else {
                host.logInfo("stop_foreground reason=idle_grace wasStarted=true")
                host.stopForeground(wasStarted = true)
                pausedSignature = null
            }
            isStarted = false
            signature = null
            host.onSyncStateChanged()
        }
    }

    private val watchdogRunnable = object : Runnable {
        override fun run() {
            if (!watchdogScheduled) return
            if (!host.hasPlaybackToKeepAlive || !isStarted) {
                stopWatchdog()
                return
            }
            repairNotificationIfMissing()
            environment.postDelayed(this, watchdogIntervalMs)
        }
    }

    fun repairNotificationIfMissing() {
        if (!isStarted || !host.hasPlaybackToKeepAlive) return
        if (host.isForegroundNotificationPosted() == false) {
            startOrUpdate(forceRefresh = true)
        }
    }

    fun sync() {
        host.onSyncStateChanged()
        if (host.hasPlaybackToKeepAlive) {
            pausedSignature = null
            cancelIdleStop()
            if (startOrUpdate().playbackAllowed) {
                host.onActiveSync()
                ensureWatchdog()
            } else {
                stopWatchdog()
            }
        } else {
            val targetDelayMs = if (host.hasActiveUiListeners) idleGracePeriodMs else 0L
            if (targetDelayMs > 0L && isStarted && !idleGraceStopScheduled) {
                // Defer to the next looper turn so an in-progress prepareSession/track-switch
                // finishes before demoting foreground, while still updating a paused
                // notification promptly instead of waiting for the full idle grace period.
                idleGraceStopScheduled = true
                environment.postDelayed(idleGraceStopForeground, 0L)
            } else if (targetDelayMs == 0L && idleGraceStopScheduled) {
                environment.remove(idleGraceStopForeground)
                idleGraceStopScheduled = false
            }
            if (!isStarted && host.hasPausedNotification) {
                refreshPausedNotification()
            }
            if (!idleStopScheduled || targetDelayMs < idleStopDelayMs) {
                if (idleStopScheduled) environment.remove(idleStop)
                // Let the current player callback finish before releasing its session,
                // or keep a short grace window while the foreground UI is still attached.
                idleStopScheduled = true
                idleStopDelayMs = targetDelayMs
                environment.postDelayed(idleStop, targetDelayMs)
            }
        }
    }

    fun refreshPausedNotification() {
        if (isStarted || host.hasPlaybackToKeepAlive || !host.hasPausedNotification) return
        val nextSignature = host.pausedNotificationSignature() ?: return
        if (nextSignature == pausedSignature) return
        host.updatePausedNotification()
        pausedSignature = nextSignature
    }

    fun demoteToPaused(reason: String) {
        cancelIdleStop()
        stopWatchdog()
        val wasStarted = isStarted
        val nextSignature = host.pausedNotificationSignature()
        if (!wasStarted && nextSignature != null && nextSignature == pausedSignature) {
            return
        }
        host.logInfo("demote_foreground_paused reason=$reason wasStarted=$wasStarted")
        host.demoteToPausedNotification(wasStarted = wasStarted)
        isStarted = false
        signature = null
        pausedSignature = nextSignature
        host.onSyncStateChanged()
    }

    fun startOrUpdate(
        forceRefresh: Boolean = false
    ): NativePlaybackForegroundStartResult {
        if (host.playbackSuspended) return NativePlaybackForegroundStartResult.SKIPPED
        val nextSignature = host.playbackSignature() ?: return NativePlaybackForegroundStartResult.SKIPPED
        if (!forceRefresh && isStarted && signature == nextSignature) {
            return NativePlaybackForegroundStartResult.ALREADY_STARTED
        }
        val needsPromotion = !isStarted || forceRefresh || signature == BOOTSTRAP_SIGNATURE
        return try {
            if (needsPromotion) {
                host.startPlaybackForeground()
                isStarted = true
                signature = nextSignature
                pausedSignature = null
                host.logInfo("start_foreground_success forceRefresh=$forceRefresh")
                NativePlaybackForegroundStartResult.STARTED
            } else {
                host.updatePlaybackForeground()
                signature = nextSignature
                pausedSignature = null
                host.logInfo("update_foreground_notification_success")
                NativePlaybackForegroundStartResult.ALREADY_STARTED
            }
        } catch (error: Exception) {
            host.logWarn(
                "start_foreground_failed forceRefresh=$forceRefresh needsPromotion=$needsPromotion",
                error
            )
            if (isStarted) {
                if (needsPromotion) {
                    runCatching { host.updatePlaybackForeground() }
                }
                NativePlaybackForegroundStartResult.ALREADY_STARTED
            } else {
                NativePlaybackForegroundStartResult.FAILED
            }
        }
    }

    fun startBootstrap(): NativePlaybackForegroundStartResult {
        if (isStarted) {
            host.onSyncStateChanged()
            return NativePlaybackForegroundStartResult.ALREADY_STARTED
        }
        return try {
            host.startBootstrapForeground()
            isStarted = true
            signature = BOOTSTRAP_SIGNATURE
            host.onSyncStateChanged()
            host.logInfo("start_bootstrap_foreground_success")
            NativePlaybackForegroundStartResult.STARTED
        } catch (error: Exception) {
            host.logWarn("start_bootstrap_foreground_failed", error)
            NativePlaybackForegroundStartResult.FAILED
        }
    }

    private fun cancelIdleStop() {
        if (idleGraceStopScheduled) {
            environment.remove(idleGraceStopForeground)
            idleGraceStopScheduled = false
        }
        if (!idleStopScheduled) return
        environment.remove(idleStop)
        idleStopScheduled = false
        idleStopDelayMs = -1L
    }

    private fun ensureWatchdog() {
        if (watchdogScheduled) return
        watchdogScheduled = true
        environment.postDelayed(watchdogRunnable, watchdogIntervalMs)
    }

    private fun stopWatchdog() {
        if (!watchdogScheduled) return
        environment.remove(watchdogRunnable)
        watchdogScheduled = false
    }

    fun stop(reason: String) {
        cancelIdleStop()
        stopWatchdog()
        host.logInfo("stop_foreground reason=$reason wasStarted=$isStarted")
        host.stopForeground(wasStarted = isStarted)
        isStarted = false
        signature = null
        pausedSignature = null
        host.onSyncStateChanged()
    }

    fun shutdown() {
        pendingPlaybackStarts.values.forEach(environment::remove)
        pendingPlaybackStarts.clear()
        stop(reason = "on_destroy")
    }

    private companion object {
        const val BOOTSTRAP_SIGNATURE = "bootstrap"
    }
}
