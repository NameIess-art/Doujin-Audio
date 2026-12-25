package com.doujin.audio

import android.app.Notification
import android.app.NotificationManager
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.net.Uri
import android.os.Looper
import android.view.View
import android.widget.FrameLayout
import com.doujin.audio.player.widget.StandardPlaybackWidget
import com.doujin.audio.player.widget.PlaybackWidget
import com.doujin.audio.player.video.NativeVideoOutputBinding
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import com.doujin.audio.channel.ChannelErrorCodes
import com.doujin.audio.channel.NativePlaybackMethods
import com.doujin.audio.player.common.NativePlaybackBridge
import com.doujin.audio.player.common.NativePrepareSessionArguments
import com.doujin.audio.player.common.parsePlaybackCommand
import com.doujin.audio.player.notification.NativeForegroundPlaybackNotification
import com.doujin.audio.player.notification.NativeNotificationArtworkLoader
import com.doujin.audio.player.notification.PausedNotificationSession
import com.doujin.audio.player.notification.PlaybackDetailIntent
import com.doujin.audio.player.notification.artworkOriginKey
import com.doujin.audio.player.notification.computeNotificationArtworkSampleSize
import com.doujin.audio.player.notification.readBoundedBytes
import com.doujin.audio.player.notification.scaleDownBitmapIfNeeded
import com.doujin.audio.player.notification.stripUriFragment
import com.doujin.audio.player.recovery.NativePlaybackWakeLockController
import com.doujin.audio.player.recovery.isHeadphoneRoute
import com.doujin.audio.player.recovery.hasBluetoothMediaOutput
import com.doujin.audio.player.service.NativePlaybackForegroundCoordinator
import com.doujin.audio.player.service.NativePlaybackService
import com.doujin.audio.player.notification.NativePlaybackNotificationHost
import com.doujin.audio.player.service.nativePlaybackTransportAction
import com.doujin.audio.player.session.MediaSessionPlayer
import com.doujin.audio.player.session.NativeAudioEffects
import com.doujin.audio.player.session.NativeMediaItemDescriptor
import com.doujin.audio.player.session.NativeMediaSessionHost
import com.doujin.audio.player.session.NativePlaybackSessionManager
import com.doujin.audio.player.session.NativePlaybackStatePersistenceCoordinator
import com.doujin.audio.player.session.NativePlaybackStateStore
import com.doujin.audio.player.session.PausedMediaSessionPlayer
import io.flutter.plugin.common.MethodCall
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.util.ReflectionHelpers
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import okhttp3.Call
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Timeout

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], manifest = Config.NONE)
class NativePlaybackNotificationTest {
    private val context: Context get() = RuntimeEnvironment.getApplication()

    @Test
    fun `widget and video access follow the live controller across service restarts`() {
        val source = NativePlaybackService.videoOutputSource
        val available = mutableListOf<Boolean>()
        source.observe("test-video") { available += source.current() != null }
        try {
            assertNull(source.current())
            assertNull(PlaybackWidget.controller())
            repeat(2) {
                val service = Robolectric.buildService(NativePlaybackService::class.java).create().get()
                try {
                    assertNotNull(PlaybackWidget.controller())
                    val host = checkNotNull(source.current())
                    val output = object : NativeVideoOutputBinding<Player> {
                        override fun bindPlayer(player: Player?) = Unit
                        override fun setKeepScreenOn(keepScreenOn: Boolean) = Unit
                    }
                    val notifications = ReflectionHelpers.callInstanceMethod<NativePlaybackNotificationHost>(
                        service, "getNotificationHost"
                    )
                    assertSame(notifications, PlaybackWidget.controller())
                    assertFalse(notifications.hasActiveUiListeners)
                    host.attach("test-session", "test-video", output) {}
                    assertTrue(notifications.hasActiveUiListeners)
                    host.detach("test-session", "test-video")
                    assertFalse(notifications.hasActiveUiListeners)
                } finally {
                    service.onDestroy()
                }
                assertNull(PlaybackWidget.controller())
                assertNull(source.current())
            }
        } finally {
            source.removeObserver("test-video")
        }
        assertEquals(listOf(true, false, true, false), available)
    }

    @Test
    fun `artwork loader caches deduplicates enforces failure cooldown and scales local files`() {
        var now = 1_000L
        var loads = 0
        val loadedCallbacks = mutableListOf<String>()
        val pendingTasks = mutableListOf<Runnable>()
        val bitmap = Bitmap.createBitmap(64, 64, Bitmap.Config.ARGB_8888)
        val loader = NativeNotificationArtworkLoader(
            context = context,
            onArtworkLoaded = loadedCallbacks::add,
            postMain = { it.run() },
            executor = Executor { pendingTasks += it },
            elapsedRealtimeMs = { now },
            loadFromUriOverride = { uri ->
                loads += 1
                if (uri.toString().contains("missing")) null else bitmap
            }
        )

        val uri = Uri.parse("file:///cover.jpg")
        val first = loader.loadBitmap(uri)
        val second = loader.loadBitmap(uri)
        assertSame(first, second)
        assertEquals(1, pendingTasks.size)

        pendingTasks.removeAt(0).run()
        assertSame(bitmap, first.get(1, TimeUnit.SECONDS))
        assertSame(bitmap, loader.peekCached(uri.toString()))
        assertEquals(listOf(uri.toString()), loadedCallbacks)
        assertEquals(1, loads)

        // Cache hit does not schedule another load.
        val third = loader.loadBitmap(uri)
        assertSame(bitmap, third.get(1, TimeUnit.SECONDS))
        assertTrue(pendingTasks.isEmpty())

        // Failed URI enters cooldown so requestIfNeeded does not spin-loop.
        loader.requestIfNeeded("https://example.test/missing.jpg")
        assertEquals(1, pendingTasks.size)
        pendingTasks.removeAt(0).run()
        assertEquals(2, loads)

        loader.requestIfNeeded("https://example.test/missing.jpg")
        assertTrue(pendingTasks.isEmpty())

        // Invalidate clears failure cooldown and allows an immediate retry.
        loader.invalidate("https://example.test/missing.jpg")
        loader.requestIfNeeded("https://example.test/missing.jpg")
        assertEquals(1, pendingTasks.size)
        pendingTasks.removeAt(0).run()
        assertEquals(3, loads)

        // After cooldown expires, retry is allowed again.
        now += NativeNotificationArtworkLoader.FAILURE_COOLDOWN_MS + 1L
        loader.requestIfNeeded("https://example.test/missing.jpg")
        assertEquals(1, pendingTasks.size)
        loader.shutdown()
    }

    @Test
    fun `notification skips obsolete requests but preserves Media3 consumers`() {
        val pending = mutableListOf<Runnable>()
        val loaded = mutableListOf<String>()
        val bitmap = Bitmap.createBitmap(16, 16, Bitmap.Config.ARGB_8888)
        val loader = NativeNotificationArtworkLoader(
            context = context,
            postMain = { it.run() },
            executor = Executor { pending += it },
            loadFromUriOverride = { loaded += it.toString(); bitmap }
        )
        val shared = "https://example.test/a.jpg"
        val obsolete = "https://example.test/b.jpg"
        val current = "file:///c.jpg"
        loader.requestIfNeeded(shared)
        val future = loader.loadBitmap(Uri.parse(shared))
        loader.requestIfNeeded(obsolete)
        loader.requestIfNeeded(current)
        pending.forEach { it.run() }
        assertSame(bitmap, future.get(1, TimeUnit.SECONDS))
        assertEquals(listOf(shared, current), loaded)
        loader.requestIfNeeded(obsolete)
        loader.requestIfNeeded(current)
        pending.last().run()
        assertEquals(listOf(shared, current), loaded)
        loader.shutdown()
    }

    @Test
    fun `artwork sampling and byte cap helpers constrain oversized images`() {
        assertEquals(1, computeNotificationArtworkSampleSize(512, 512, 512))
        assertEquals(2, computeNotificationArtworkSampleSize(1200, 800, 512))
        assertEquals(4, computeNotificationArtworkSampleSize(2400, 2400, 512))

        val oversized = Bitmap.createBitmap(1024, 512, Bitmap.Config.ARGB_8888)
        val scaled = scaleDownBitmapIfNeeded(oversized, 512)
        assertEquals(512, scaled.width)
        assertEquals(256, scaled.height)

        val small = ByteArray(16) { it.toByte() }
        assertEquals(16, readBoundedBytes(ByteArrayInputStream(small), 16)?.size)
        assertNull(readBoundedBytes(ByteArrayInputStream(small), 15))

        // Verify local PNG file decode path end-to-end.
        val tempFile = File(context.cacheDir, "notif_cover_test.png")
        try {
            val source = Bitmap.createBitmap(800, 800, Bitmap.Config.ARGB_8888)
            FileOutputStream(tempFile).use { stream ->
                source.compress(Bitmap.CompressFormat.PNG, 100, stream)
            }
            val fileLoader = NativeNotificationArtworkLoader(
                context = context,
                postMain = { it.run() },
                executor = Executor { it.run() }
            )
            try {
                val decoded = fileLoader.loadBitmap(Uri.fromFile(tempFile)).get(2, TimeUnit.SECONDS)
                assertTrue(decoded.width <= NativeNotificationArtworkLoader.MAX_ARTWORK_DIMENSION_PX)
                assertTrue(decoded.height <= NativeNotificationArtworkLoader.MAX_ARTWORK_DIMENSION_PX)
            } finally {
                fileLoader.shutdown()
            }
        } finally {
            tempFile.delete()
        }
    }

    @Test
    fun `notification uses monochrome status icon vector actions artwork and swipe dismiss when paused`() {
        val service = Robolectric.buildService(NativePlaybackService::class.java).get()
        val notificationHelper = NativeForegroundPlaybackNotification(service) { command, _ ->
            Intent(service, NativePlaybackService::class.java).apply {
                action = nativePlaybackTransportAction
                putExtra("transport_command", command)
            }
        }
        val artwork = Bitmap.createBitmap(128, 128, Bitmap.Config.ARGB_8888)
        val playIntent = android.app.PendingIntent.getService(
            service, 1, Intent(service, NativePlaybackService::class.java),
            android.app.PendingIntent.FLAG_IMMUTABLE
        )
        val prevIntent = android.app.PendingIntent.getService(
            service, 2, Intent(service, NativePlaybackService::class.java),
            android.app.PendingIntent.FLAG_IMMUTABLE
        )
        val nextIntent = android.app.PendingIntent.getService(
            service, 3, Intent(service, NativePlaybackService::class.java),
            android.app.PendingIntent.FLAG_IMMUTABLE
        )
        val dismissIntent = android.app.PendingIntent.getService(
            service, 4, Intent(service, NativePlaybackService::class.java),
            android.app.PendingIntent.FLAG_IMMUTABLE
        )

        val playing = notificationHelper.buildNotification(
            title = "Track A",
            subtitle = "Work A",
            isPlaying = true,
            ongoing = true,
            hasPrevious = true,
            hasNext = true,
            previousIntent = prevIntent,
            playPauseIntent = playIntent,
            nextIntent = nextIntent,
            deleteIntent = dismissIntent,
            artwork = artwork
        )
        assertEquals(R.drawable.ic_stat_playback, playing.smallIcon.resId)
        assertTrue((playing.flags and Notification.FLAG_ONGOING_EVENT) != 0)
        assertNull(playing.deleteIntent)
        assertNotNull(playing.getLargeIcon())
        assertEquals(3, playing.actions.size)
        assertEquals(R.drawable.ic_notification_previous, playing.actions[0].getIcon().resId)
        assertEquals(R.drawable.ic_notification_pause, playing.actions[1].getIcon().resId)
        assertEquals(R.drawable.ic_notification_next, playing.actions[2].getIcon().resId)

        val paused = notificationHelper.buildNotification(
            title = "Track A",
            subtitle = "Work A",
            isPlaying = false,
            ongoing = false,
            hasPrevious = true,
            hasNext = false,
            previousIntent = prevIntent,
            playPauseIntent = playIntent,
            nextIntent = nextIntent,
            deleteIntent = dismissIntent,
            artwork = artwork
        )
        assertEquals(R.drawable.ic_stat_playback, paused.smallIcon.resId)
        assertTrue((paused.flags and Notification.FLAG_ONGOING_EVENT) == 0)
        assertSame(dismissIntent, paused.deleteIntent)
        assertNotNull(paused.getLargeIcon())
        assertEquals(2, paused.actions.size)
        assertEquals(R.drawable.ic_notification_previous, paused.actions[0].getIcon().resId)
        assertEquals(R.drawable.ic_notification_play, paused.actions[1].getIcon().resId)
    }

    @Test
    fun `paused media session player exposes metadata and dispatches resume skip seek and stop`() {
        var resumed = 0
        var previous = 0
        var next = 0
        var seekedTo: Long? = null
        var stopped = 0
        val player = PausedMediaSessionPlayer(
            looper = Looper.getMainLooper(),
            initialSnapshot = PausedNotificationSession(
                sessionId = "s1",
                path = "/a.mp3",
                title = "Track 1",
                subtitle = "Work 1",
                artUri = "file:///cover1.jpg",
                hasPrevious = true,
                hasNext = true,
                positionMs = 15_000L,
                durationMs = 60_000L
            ),
            onResume = { resumed++ },
            onPrevious = { previous++ },
            onNext = { next++ },
            onSeek = { seekedTo = it },
            onStop = { stopped++ }
        )
        try {
            assertFalse(player.playWhenReady)
            assertEquals(Player.STATE_READY, player.playbackState)
            assertEquals("Track 1", player.mediaMetadata.title?.toString())
            assertEquals("Work 1", player.mediaMetadata.artist?.toString())
            assertEquals("file:///cover1.jpg", player.mediaMetadata.artworkUri?.toString())
            assertEquals(15_000L, player.currentPosition)
            assertEquals(60_000L, player.duration)
            assertTrue(player.hasPreviousMediaItem())
            assertTrue(player.hasNextMediaItem())

            player.play()
            player.seekToPreviousMediaItem()
            player.seekToNextMediaItem()
            player.seekTo(30_000L)
            player.stop()
            shadowOf(Looper.getMainLooper()).idle()

            assertEquals(1, resumed)
            assertEquals(1, previous)
            assertEquals(1, next)
            assertEquals(30_000L, seekedTo)
            assertEquals(1, stopped)

            player.updateSnapshot(
                PausedNotificationSession(
                    sessionId = "s1",
                    path = "/a.mp3",
                    title = "Track 1",
                    subtitle = "Work 1",
                    artUri = "file:///cover2.jpg",
                    hasPrevious = false,
                    hasNext = true,
                    positionMs = 30_000L,
                    durationMs = 60_000L
                )
            )
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals("file:///cover2.jpg", player.mediaMetadata.artworkUri?.toString())
            assertFalse(player.hasPreviousMediaItem())
            assertTrue(player.hasNextMediaItem())
        } finally {
            player.release()
        }
    }

    @Test
    fun `media session player serves live artwork override for matching item and notifies listeners`() {
        val delegate = ExoPlayer.Builder(context).setUsePlatformDiagnostics(false).build()
        val item = MediaItem.Builder()
            .setMediaId("/audio/a.mp3")
            .setUri("file:///audio/a.mp3")
            .setMediaMetadata(MediaMetadata.Builder().setTitle("A").build())
            .build()
        delegate.setMediaItem(item)
        var overrideUri: String? = null
        var privatePlayback = false
        var hasOverride = false
        val wrapped = MediaSessionPlayer(
            delegate = delegate,
            onSetPlayWhenReady = {},
            privatePlayback = { privatePlayback },
            hasArtworkOverride = { it == "/audio/a.mp3" && hasOverride },
            artworkOverrideFor = { overrideUri }
        )
        val receivedArtUris = mutableListOf<String?>()
        val listener = object : Player.Listener {
            override fun onMediaMetadataChanged(mediaMetadata: MediaMetadata) {
                receivedArtUris += mediaMetadata.artworkUri?.toString()
            }
        }
        wrapped.addListener(listener)
        try {
            assertNull(wrapped.mediaMetadata.artworkUri)
            hasOverride = true
            overrideUri = "file:///cache/cover.webp"
            wrapped.notifyMediaMetadataChanged()

            assertEquals("file:///cache/cover.webp", wrapped.mediaMetadata.artworkUri?.toString())
            assertEquals("file:///cache/cover.webp", wrapped.currentMediaItem?.mediaMetadata?.artworkUri?.toString())
            assertEquals(listOf("file:///cache/cover.webp"), receivedArtUris)
            privatePlayback = true
            wrapped.notifyMediaMetadataChanged(privacyChanged = true)
            assertNull(receivedArtUris.last())
            assertEquals("Doujin Audio", wrapped.mediaMetadata.title)
            assertNull(wrapped.currentMediaItem?.mediaMetadata?.artworkUri)
            assertEquals("track-0", wrapped.currentTimeline.getWindow(0, androidx.media3.common.Timeline.Window()).mediaItem.mediaId)
            privatePlayback = false
            wrapped.notifyMediaMetadataChanged(privacyChanged = true)
            assertEquals("file:///cache/cover.webp", receivedArtUris.last())
        } finally {
            wrapped.removeListener(listener)
            delegate.release()
        }
    }

    @Test
    fun `only known personal routes without a parallel speaker are accepted`() {
        assertTrue(isHeadphoneRoute(listOf(AudioDeviceInfo.TYPE_WIRED_HEADSET)))
        assertTrue(isHeadphoneRoute(listOf(AudioDeviceInfo.TYPE_USB_HEADSET)))
        assertTrue(isHeadphoneRoute(listOf(AudioDeviceInfo.TYPE_BLUETOOTH_A2DP)))
        assertTrue(isHeadphoneRoute(listOf(AudioDeviceInfo.TYPE_BLE_HEADSET)))
        assertFalse(isHeadphoneRoute(emptyList()))
        assertFalse(isHeadphoneRoute(listOf(AudioDeviceInfo.TYPE_UNKNOWN)))
        assertFalse(isHeadphoneRoute(listOf(AudioDeviceInfo.TYPE_BLE_SPEAKER)))
        assertFalse(isHeadphoneRoute(listOf(AudioDeviceInfo.TYPE_WIRED_HEADPHONES, AudioDeviceInfo.TYPE_BUILTIN_SPEAKER)))
    }

    @Test
    fun `selected bluetooth can resolve missing media devices but never override a speaker`() {
        val speaker = AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
        val sco = AudioDeviceInfo.TYPE_BLUETOOTH_SCO
        val a2dp = AudioDeviceInfo.TYPE_BLUETOOTH_A2DP
        val outputs = listOf(speaker, sco, a2dp)
        assertTrue(isHeadphoneRoute(emptyList()) { hasBluetoothMediaOutput(outputs) })
        assertFalse(isHeadphoneRoute(emptyList()) { hasBluetoothMediaOutput(listOf(speaker, sco)) })
        assertFalse(isHeadphoneRoute(listOf(speaker)) { true })
        assertFalse(isHeadphoneRoute(listOf(a2dp, speaker)) { true })
    }

    @Test
    fun `without a headphone route autoplay play and timer resume are rejected but staging is allowed`() {
        val service = Robolectric.buildService(NativePlaybackService::class.java).create().get()
        val original = NativePlaybackStateStore.loadPlaybackBehavior(context)
        val wav = writeSilentWav(File(context.cacheDir, "headphones.wav"))
        val args = NativePrepareSessionArguments(
            sessionId = "headphones", uri = wav.toURI().toString(), path = wav.absolutePath,
            title = "Track", subtitle = null, artUri = null, startPositionMs = 0L,
            autoPlay = true, volume = 1f, speed = 1f, audioEffects = NativeAudioEffects(),
            repeatOne = false, queue = listOf(
                NativeMediaItemDescriptor(wav.absolutePath, wav.toURI().toString(), "Track", null, null)
            ), queueStartIndex = 0, repeatAll = false,
            shuffle = false, candidateUris = emptyList(), deferPlayerCreation = false
        )
        try {
            service.setPlaybackBehavior(false, false, false, false, true, headphonesOnly = true)
            assertTrue(NativePlaybackStateStore.loadPlaybackBehavior(context).headphonesOnly)
            assertEquals("headphones_required", service.prepareSession(args)["error"])
            assertEquals(true, service.prepareSession(args.copy(autoPlay = false, deferPlayerCreation = true))["ok"])
            assertEquals("headphones_required", service.play(args.sessionId)["error"])
            assertTrue(service.resumeSessionsForTimer(listOf(args.sessionId)).resumedSessionIds.isEmpty())
            service.setPlaybackBehavior(false, false, false, false, true, headphonesOnly = false)
            assertEquals(true, service.play(args.sessionId)["ok"])
            val sessions = ReflectionHelpers.callInstanceMethod<NativePlaybackSessionManager>(service, "getSessionManager")
            val player = checkNotNull(sessions.get(args.sessionId)?.playerOrNull())
            assertTrue(player.playWhenReady)
            service.setPlaybackBehavior(false, false, false, false, true, headphonesOnly = true)
            assertFalse(player.playWhenReady)
        } finally {
            service.onDestroy()
            NativePlaybackStateStore.savePlaybackBehavior(context, original)
            wav.delete()
        }
    }

    @Test
    fun `pausing active session retains dismissible notification supports resume skip artwork update and dismiss`() {
        val service = Robolectric.buildService(NativePlaybackService::class.java).create().get()
        val sessions = ReflectionHelpers.callInstanceMethod<NativePlaybackSessionManager>(service, "getSessionManager")
        val foreground = ReflectionHelpers.callInstanceMethod<NativePlaybackForegroundCoordinator>(service, "getForegroundCoordinator")
        val wakeLocks = ReflectionHelpers.callInstanceMethod<NativePlaybackWakeLockController>(service, "getWakeLocks")
        val mediaHost = ReflectionHelpers.callInstanceMethod<NativeMediaSessionHost>(service, "getMediaSessionHost")
        val persistence = ReflectionHelpers.callInstanceMethod<NativePlaybackStatePersistenceCoordinator>(service, "getStatePersistence")
        val audioManager = service.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        shadowOf(audioManager).setNextFocusRequestResponse(AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
        val notificationManager = shadowOf(service.getSystemService(NotificationManager::class.java))
        notificationManager.setNotificationsEnabled(true)

        val wav1 = writeSilentWav(File(context.cacheDir, "notif_t1.wav"))
        val wav2 = writeSilentWav(File(context.cacheDir, "notif_t2.wav"))
        val track1 = NativeMediaItemDescriptor(wav1.absolutePath, wav1.toURI().toString(), "Track 1", "Work 1", null)
        val track2 = NativeMediaItemDescriptor(wav2.absolutePath, wav2.toURI().toString(), "Track 2", "Work 1", null)
        val sessionId = "notif-lifecycle"
        try {
            val prepared = service.prepareSession(
                NativePrepareSessionArguments(
                    sessionId = sessionId,
                    uri = track1.uri,
                    path = track1.path,
                    title = track1.title,
                    subtitle = track1.subtitle,
                    artUri = null,
                    startPositionMs = 0L,
                    autoPlay = true,
                    volume = 1f,
                    speed = 1f,
                    audioEffects = NativeAudioEffects(),
                    repeatOne = false,
                    queue = listOf(track1, track2),
                    queueStartIndex = 0,
                    repeatAll = true,
                    shuffle = false,
                    candidateUris = emptyList(),
                    deferPlayerCreation = false,
                    definitionRevision = NativePlaybackStateStore.sessionRevision(sessionId)
                )
            )
            assertEquals(true, prepared["ok"])
            assertTrue(foreground.isStarted)
            assertNotNull(mediaHost.current())

            // Live artwork update reaches the active session without recreating ExoPlayer.
            val activePlayer = checkNotNull(sessions.get(sessionId)?.playerOrNull())
            assertEquals("Track 1", service.widgetState?.title)
            assertEquals("Work 1", service.widgetState?.workSubtitle)
            assertEquals("Work 1", service.widgetState?.displaySubtitle)
            assertEquals(true, service.widgetState?.playing)
            assertNull(service.widgetState?.subtitle)
            fun assertDisplayedCue(expected: String?) {
                val posted = notificationManager.getNotification(NativeForegroundPlaybackNotification.NOTIFICATION_ID)
                assertEquals(expected, posted.extras.getCharSequence(Notification.EXTRA_TEXT)?.toString())
                val metadata = checkNotNull(mediaHost.current()).player.mediaMetadata
                assertEquals(expected, metadata.artist?.toString())
                assertEquals(expected, metadata.subtitle?.toString())
            }
            assertDisplayedCue(null)
            val events = mutableListOf<Map<String, Any?>>()
            service.addStateListener("notification-test", events::add)
            val target = events.last { it["eventType"] == "subtitleTarget" }
            assertEquals(sessionId, target["sessionId"])
            assertEquals(track1.path, target["path"])
            service.removeStateListener("notification-test")
            service.updatePlaybackSubtitle(sessionId, track1.path, "Opening")
            assertDisplayedCue("Opening")
            service.updatePlaybackSubtitle(sessionId, track1.path, null)
            assertDisplayedCue(null)
            val widgets = shadowOf(AppWidgetManager.getInstance(context))
            widgets.createWidget(StandardPlaybackWidget::class.java, R.layout.widget_standard)
            service.updatePlaybackSubtitle(sessionId, track1.path, "First cue")
            assertDisplayedCue("First cue")
            assertEquals("Work 1", sessions.get(sessionId)?.subtitle)
            assertEquals("First cue", service.widgetState?.subtitle)
            assertEquals("First cue", service.widgetState?.displaySubtitle)
            assertEquals(true, service.updateArtwork(sessionId, track1.path, "file:///cover1.png")["ok"])
            assertEquals("file:///cover1.png", sessions.get(sessionId)?.artUri)
            assertSame(activePlayer, sessions.get(sessionId)?.playerOrNull())

            // Pausing demotes foreground, releases wake locks, retires ExoPlayer, and keeps a
            // dismissible paused notification backed by PausedMediaSessionPlayer.
            val activeNotification = notificationManager.getNotification(NativeForegroundPlaybackNotification.NOTIFICATION_ID)
            assertEquals(sessionId, PlaybackDetailIntent.read(shadowOf(activeNotification.contentIntent).savedIntent))
            assertEquals(sessionId, PlaybackDetailIntent.read(shadowOf(checkNotNull(mediaHost.current()?.sessionActivity)).savedIntent))
            val pauseAction = activeNotification.actions.single { it.getIcon().resId == R.drawable.ic_notification_pause }
            service.onStartCommand(shadowOf(pauseAction.actionIntent).savedIntent, 0, 1)
            shadowOf(Looper.getMainLooper()).idle()

            assertFalse(foreground.isStarted)
            assertFalse(wakeLocks.isCpuWakeHeld)
            assertFalse(wakeLocks.isWifiWakeHeld)
            assertTrue(mediaHost.isAttachedToPausedSession(sessionId))
            assertEquals(false, service.widgetState?.playing)
            assertEquals("First cue", service.widgetState?.subtitle)
            assertFalse(shadowOf(service).isStoppedBySelf)
            assertDisplayedCue("First cue")
            service.updatePlaybackSubtitle(sessionId, track1.path, "Paused cue")
            assertDisplayedCue("Paused cue")
            val posted = notificationManager.getNotification(NativeForegroundPlaybackNotification.NOTIFICATION_ID)
            assertNotNull(posted)
            assertTrue((posted.flags and Notification.FLAG_ONGOING_EVENT) == 0)
            assertNotNull(posted.deleteIntent)
            assertEquals(sessionId, PlaybackDetailIntent.read(shadowOf(posted.contentIntent).savedIntent))

            service.setPlaybackBehavior(true, true, true, false, true, headphonesOnly = false)
            shadowOf(Looper.getMainLooper()).idle()
            val hidden = notificationManager.getNotification(NativeForegroundPlaybackNotification.NOTIFICATION_ID)
            assertEquals("Doujin Audio", hidden.extras.getCharSequence(Notification.EXTRA_TITLE))
            assertEquals("Doujin Audio", mediaHost.current()?.player?.mediaMetadata?.title)
            assertNull(mediaHost.current()?.player?.mediaMetadata?.artworkUri)
            val privateWidget = checkNotNull(service.widgetState)
            service.updatePlaybackSubtitle(sessionId, track1.path, "Hidden cue")
            assertDisplayedCue(null)
            assertNull(service.widgetState?.subtitle)
            assertNull(privateWidget.title)
            assertNull(privateWidget.subtitle)
            assertNull(privateWidget.workSubtitle)
            assertNull(privateWidget.displaySubtitle)
            assertNull(privateWidget.artwork)
            service.setPlaybackBehavior(false, true, true, false, true, headphonesOnly = false)
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals("Track 1", mediaHost.current()?.player?.mediaMetadata?.title)

            // Artwork update while paused updates PausedMediaSessionPlayer too.
            assertEquals(true, service.updateArtwork(sessionId, track1.path, "file:///cover1_hd.png")["ok"])
            assertEquals(
                "file:///cover1_hd.png",
                mediaHost.current()?.player?.mediaMetadata?.artworkUri?.toString()
            )

            assertNotNull(sessions.get(sessionId))
            assertNull(sessions.get(sessionId)?.playerOrNull())
            val playAction = posted.actions.single { it.getIcon().resId == R.drawable.ic_notification_play }
            assertFalse(pauseAction.actionIntent == playAction.actionIntent)

            // Transport NEXT while paused steps queue to Track 2 and updates paused notification.
            val next = posted.actions.single { it.getIcon().resId == R.drawable.ic_notification_next }
            service.onStartCommand(shadowOf(next.actionIntent).savedIntent, 0, 2)
            assertEquals("Track 2", mediaHost.current()?.player?.mediaMetadata?.title?.toString())
            assertEquals("Track 2", service.widgetState?.title)
            assertFalse(foreground.isStarted)
            assertTrue(NativePlaybackStateStore.awaitPendingPersistence())

            val widget = StandardPlaybackWidget()
            val pausedView = widget.render(context, service.widgetState, 130).apply(context, FrameLayout(context))
            fun clickWidget(view: View, id: Int) {
                assertTrue(view.findViewById<View>(id).performClick())
                val sent = shadowOf(RuntimeEnvironment.getApplication()).broadcastIntents.last {
                    it.component?.className == StandardPlaybackWidget::class.java.name
                }
                widget.onReceive(context, sent)
            }
            clickWidget(pausedView, R.id.widget_previous)
            assertEquals("Track 1", service.widgetState?.title)
            clickWidget(pausedView, R.id.widget_next)
            assertEquals("Track 2", service.widgetState?.title)
            val stale = widget.render(context, service.widgetState?.copy(sessionId = "obsolete"), 130)
                .apply(context, FrameLayout(context))
            clickWidget(stale, R.id.widget_previous)
            assertEquals("Track 2", service.widgetState?.title)

            shadowOf(audioManager).setNextFocusRequestResponse(AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
            clickWidget(pausedView, R.id.widget_toggle)
            assertTrue(foreground.isStarted)
            assertEquals(true, service.widgetState?.playing)
            val playingView = widget.render(context, service.widgetState, 130).apply(context, FrameLayout(context))
            checkNotNull(sessions.get(sessionId)).isTemporary = true
            service.updatePlaybackSubtitle(sessionId, track2.path, "Second\ncue")
            val colors = listOf("light", "dark").flatMap { prefix ->
                listOf("Surface", "Primary", "OnPrimary", "Title", "Subtitle").map { prefix + it }
            }.associateWith { 0xff123456.toInt() }
            service.updateWidgetCover(sessionId, track2.path, colors)
            service.updateWidgetCover(sessionId, track1.path, null)
            assertEquals(colors, service.widgetState?.coverColors)
            service.updatePlaybackSubtitle(sessionId, track1.path, "Late cue")
            assertDisplayedCue("Second cue")
            clickWidget(playingView, R.id.widget_toggle)
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(false, service.widgetState?.playing)
            assertEquals("Track 2", service.widgetState?.title)
            assertEquals("Second cue", service.widgetState?.subtitle)
            assertEquals(colors, service.widgetState?.coverColors)
            clickWidget(pausedView, R.id.widget_toggle)
            assertEquals(true, service.widgetState?.playing)
            assertEquals("Track 2", service.widgetState?.title)
            checkNotNull(sessions.get(sessionId)).isTemporary = false
            clickWidget(playingView, R.id.widget_toggle)
            shadowOf(Looper.getMainLooper()).idle()
            assertTrue(mediaHost.isAttachedToPausedSession(sessionId))

            // SystemUI uses MediaSession. Foreground promotion must complete in the play callback.
            shadowOf(audioManager).setNextFocusRequestResponse(AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
            checkNotNull(mediaHost.current()).player.play()
            assertTrue(foreground.isStarted)
            assertEquals("Track 2", sessions.get(sessionId)?.title)
            assertFalse(mediaHost.isAttachedToPausedSession(sessionId))

            // Pause again, then swipe away the paused notification (DISMISS) to release MediaSession and stop service.
            checkNotNull(mediaHost.current()).player.pause()
            assertTrue(NativePlaybackStateStore.awaitPendingPersistence())
            shadowOf(Looper.getMainLooper()).idle()
            assertFalse(foreground.isStarted)
            assertTrue(mediaHost.isAttachedToPausedSession(sessionId))

            val pausedAgain = notificationManager.getNotification(NativeForegroundPlaybackNotification.NOTIFICATION_ID)
            service.onStartCommand(shadowOf(pausedAgain.deleteIntent).savedIntent, 0, 3)
            assertTrue(NativePlaybackStateStore.awaitPendingPersistence())
            shadowOf(Looper.getMainLooper()).idle()

            assertNull(mediaHost.current())
            assertNull(notificationManager.getNotification(NativeForegroundPlaybackNotification.NOTIFICATION_ID))
            assertNull(service.widgetState)
            assertTrue(shadowOf(service).isStoppedBySelf)
        } finally {
            service.onDestroy()
            assertTrue(persistence.awaitTermination())
            NativePlaybackStateStore.clearSessions(service)
            wav1.delete()
            wav2.delete()
        }
    }

    @Test
    fun `desktop widget retains cover and work info for prepared idle and paused temporary sessions`() {
        val service = Robolectric.buildService(NativePlaybackService::class.java).create().get()
        val sessions = ReflectionHelpers.callInstanceMethod<NativePlaybackSessionManager>(service, "getSessionManager")
        val persistence = ReflectionHelpers.callInstanceMethod<NativePlaybackStatePersistenceCoordinator>(service, "getStatePersistence")
        val audioManager = service.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        shadowOf(audioManager).setNextFocusRequestResponse(AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
        val notificationManager = shadowOf(service.getSystemService(NotificationManager::class.java))
        notificationManager.setNotificationsEnabled(true)

        val widgets = shadowOf(AppWidgetManager.getInstance(context))
        widgets.createWidget(StandardPlaybackWidget::class.java, R.layout.widget_standard)

        val wav = writeSilentWav(File(context.cacheDir, "widget_temp.wav"))
        val coverFile = File(context.cacheDir, "widget_cover.png")
        FileOutputStream(coverFile).use { out ->
            Bitmap.createBitmap(64, 48, Bitmap.Config.ARGB_8888)
                .compress(Bitmap.CompressFormat.PNG, 100, out)
        }
        val coverUri = coverFile.toURI().toString()
        val track = NativeMediaItemDescriptor(wav.absolutePath, wav.toURI().toString(), "Track A", "RJ999 Work", coverUri)
        val sessionId = "widget-temp-session"
        service.addStateListener("widget-test") {}
        try {
            val prepared = service.prepareSession(
                NativePrepareSessionArguments(
                    sessionId = sessionId,
                    uri = track.uri,
                    path = track.path,
                    title = track.title,
                    subtitle = track.subtitle,
                    artUri = coverUri,
                    startPositionMs = 0L,
                    autoPlay = false,
                    volume = 1f,
                    speed = 1f,
                    audioEffects = NativeAudioEffects(),
                    repeatOne = false,
                    queue = listOf(track),
                    queueStartIndex = 0,
                    repeatAll = false,
                    shuffle = false,
                    candidateUris = emptyList(),
                    deferPlayerCreation = true,
                    isTemporary = true,
                    definitionRevision = NativePlaybackStateStore.sessionRevision(sessionId)
                )
            )
            assertEquals(true, prepared["ok"])
            assertEquals("Track A", service.widgetState?.title)
            assertEquals("RJ999 Work", service.widgetState?.workSubtitle)
            assertEquals("RJ999 Work", service.widgetState?.displaySubtitle)
            assertEquals(false, service.widgetState?.playing)

            // Wait for background artwork decode to deliver bitmap to the idle widget state.
            val deadline = System.currentTimeMillis() + 3000L
            while (service.widgetState?.artwork == null && System.currentTimeMillis() < deadline) {
                shadowOf(Looper.getMainLooper()).runToNextTask()
                Thread.sleep(20L)
            }
            assertNotNull(service.widgetState?.artwork)

            // Start playback, detach UI (background app), then pause the temporary session from the app.
            assertEquals(true, service.play(sessionId)["ok"])
            assertEquals(true, service.widgetState?.playing)
            assertEquals("RJ999 Work", service.widgetState?.workSubtitle)
            assertNotNull(service.widgetState?.artwork)

            service.removeStateListener("widget-test")
            assertEquals(true, service.pause(sessionId)["ok"])
            shadowOf(Looper.getMainLooper()).idle()

            assertEquals("Track A", service.widgetState?.title)
            assertEquals("RJ999 Work", service.widgetState?.workSubtitle)
            assertEquals(false, service.widgetState?.playing)
            assertNotNull(service.widgetState?.artwork)
            assertNotNull(sessions.get(sessionId))
        } finally {
            service.removeStateListener("widget-test")
            service.onDestroy()
            assertTrue(persistence.awaitTermination())
            NativePlaybackStateStore.clearSessions(service)
            wav.delete()
            coverFile.delete()
        }
    }

    private fun writeSilentWav(file: File): File {
        val sampleRate = 8000
        val dataSize = sampleRate * 2 // 1 second of 16-bit mono silence
        val header = ByteArray(44)
        fun putAscii(offset: Int, value: String) {
            value.forEachIndexed { index, ch -> header[offset + index] = ch.code.toByte() }
        }
        fun putIntLE(offset: Int, value: Int) {
            header[offset] = (value and 0xff).toByte()
            header[offset + 1] = ((value ushr 8) and 0xff).toByte()
            header[offset + 2] = ((value ushr 16) and 0xff).toByte()
            header[offset + 3] = ((value ushr 24) and 0xff).toByte()
        }
        fun putShortLE(offset: Int, value: Int) {
            header[offset] = (value and 0xff).toByte()
            header[offset + 1] = ((value ushr 8) and 0xff).toByte()
        }
        putAscii(0, "RIFF")
        putIntLE(4, 36 + dataSize)
        putAscii(8, "WAVE")
        putAscii(12, "fmt ")
        putIntLE(16, 16)
        putShortLE(20, 1) // PCM
        putShortLE(22, 1) // mono
        putIntLE(24, sampleRate)
        putIntLE(28, sampleRate * 2)
        putShortLE(32, 2)
        putShortLE(34, 16)
        putAscii(36, "data")
        putIntLE(40, dataSize)
        FileOutputStream(file).use { out ->
            out.write(header)
            out.write(ByteArray(dataSize))
        }
        return file
    }

    @Test
    fun `updateArtwork bridge validates arguments and is a safe no-op when service is inactive`() {
        val validCall = MethodCall(
            NativePlaybackMethods.UPDATE_ARTWORK,
            mapOf("sessionId" to "s1", "path" to "/a.mp3", "artUri" to "file:///cover.png")
        )
        val parsed = parsePlaybackCommand(validCall)
        assertFalse(parsed.canStartService)
        val inactiveResponse = checkNotNull(parsed.dispatchInactive).invoke(context)
        assertEquals(true, inactiveResponse["ok"])

        val nullableCall = MethodCall(
            NativePlaybackMethods.UPDATE_ARTWORK,
            mapOf("sessionId" to "s1", "path" to "/a.mp3", "artUri" to null)
        )
        assertEquals(true, checkNotNull(parsePlaybackCommand(nullableCall).dispatchInactive).invoke(context)["ok"])

        val missingPath = MethodCall(
            NativePlaybackMethods.UPDATE_ARTWORK,
            mapOf("sessionId" to "s1", "artUri" to null)
        )
        try {
            parsePlaybackCommand(missingPath)
            fail("Expected IllegalArgumentException for missing path")
        } catch (_: IllegalArgumentException) {
            // Expected.
        }

        val badScheme = MethodCall(
            NativePlaybackMethods.UPDATE_ARTWORK,
            mapOf("sessionId" to "s1", "path" to "/a.mp3", "artUri" to "javascript:alert(1)")
        )
        try {
            parsePlaybackCommand(badScheme)
            fail("Expected IllegalArgumentException for unsupported artUri scheme")
        } catch (_: IllegalArgumentException) {
            // Expected.
        }
    }

    @Test
    fun `android 13 notification keeps largeIcon with media session active and during subtitle updates`() {
        val service = Robolectric.buildService(NativePlaybackService::class.java).create().get()
        val mediaHost = ReflectionHelpers.callInstanceMethod<NativeMediaSessionHost>(service, "getMediaSessionHost")
        val persistence = ReflectionHelpers.callInstanceMethod<NativePlaybackStatePersistenceCoordinator>(service, "getStatePersistence")
        val audioManager = service.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        shadowOf(audioManager).setNextFocusRequestResponse(AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
        val notificationManager = shadowOf(service.getSystemService(NotificationManager::class.java))
        notificationManager.setNotificationsEnabled(true)

        val wav = writeSilentWav(File(context.cacheDir, "notif_art_tiramisu.wav"))
        val coverFile = File(context.cacheDir, "notif_art_tiramisu.png")
        FileOutputStream(coverFile).use { out ->
            Bitmap.createBitmap(96, 96, Bitmap.Config.ARGB_8888).compress(Bitmap.CompressFormat.PNG, 100, out)
        }
        val coverUri = coverFile.toURI().toString()
        val track = NativeMediaItemDescriptor(wav.absolutePath, wav.toURI().toString(), "Track Art", "Work Art", coverUri)
        val sessionId = "notif-art-tiramisu"
        try {
            assertEquals(
                true,
                service.prepareSession(
                    NativePrepareSessionArguments(
                        sessionId = sessionId,
                        uri = track.uri,
                        path = track.path,
                        title = track.title,
                        subtitle = track.subtitle,
                        artUri = coverUri,
                        startPositionMs = 0L,
                        autoPlay = true,
                        volume = 1f,
                        speed = 1f,
                        audioEffects = NativeAudioEffects(),
                        repeatOne = false,
                        queue = listOf(track),
                        queueStartIndex = 0,
                        repeatAll = false,
                        shuffle = false,
                        candidateUris = emptyList(),
                        deferPlayerCreation = false,
                        definitionRevision = NativePlaybackStateStore.sessionRevision(sessionId)
                    )
                )["ok"]
            )
            assertNotNull(mediaHost.current())

            val deadline = System.currentTimeMillis() + 3_000L
            while (notificationManager.getNotification(NativeForegroundPlaybackNotification.NOTIFICATION_ID)?.getLargeIcon() == null &&
                System.currentTimeMillis() < deadline
            ) {
                shadowOf(Looper.getMainLooper()).idle()
                Thread.sleep(10)
            }
            val playingNotification = notificationManager.getNotification(NativeForegroundPlaybackNotification.NOTIFICATION_ID)
            assertNotNull(playingNotification.getLargeIcon())

            // Subtitle updates on Android 13+ must preserve the cover largeIcon.
            service.updatePlaybackSubtitle(sessionId, track.path, "Line 1")
            shadowOf(Looper.getMainLooper()).idle()
            assertNotNull(
                notificationManager.getNotification(NativeForegroundPlaybackNotification.NOTIFICATION_ID).getLargeIcon()
            )

            // Private playback mode hides notification largeIcon.
            service.setPlaybackBehavior(true, true, true, false, true, headphonesOnly = false)
            shadowOf(Looper.getMainLooper()).idle()
            assertNull(
                notificationManager.getNotification(NativeForegroundPlaybackNotification.NOTIFICATION_ID).getLargeIcon()
            )
        } finally {
            service.onDestroy()
            assertTrue(persistence.awaitTermination())
            NativePlaybackStateStore.clearSessions(service)
            wav.delete()
            coverFile.delete()
        }
    }

    @Test
    fun `media session player clears embedded artworkData when explicit work cover uri exists`() {
        val delegate = ExoPlayer.Builder(context).setUsePlatformDiagnostics(false).build()
        val embeddedBytes = byteArrayOf(1, 2, 3, 4)
        val item = MediaItem.Builder()
            .setMediaId("https://example.com/track.mp3")
            .setUri("https://example.com/track.mp3")
            .setMediaMetadata(
                MediaMetadata.Builder()
                    .setTitle("Online Track")
                    .setArtworkData(embeddedBytes, MediaMetadata.PICTURE_TYPE_FRONT_COVER)
                    .setArtworkUri(Uri.parse("https://example.com/work-cover.jpg"))
                    .build()
            )
            .build()
        delegate.setMediaItem(item)
        val wrapped = MediaSessionPlayer(
            delegate = delegate,
            onSetPlayWhenReady = {}
        )
        try {
            val metadata = wrapped.mediaMetadata
            assertEquals("https://example.com/work-cover.jpg", metadata.artworkUri?.toString())
            assertNull(metadata.artworkData)
        } finally {
            delegate.release()
        }
    }

    @Test
    fun `remote artwork loader strips source fragment and attaches registered same-origin headers`() {
        val capturedRequests = mutableListOf<Request>()
        val pngBytes = ByteArrayOutputStream().apply {
            Bitmap.createBitmap(64, 64, Bitmap.Config.ARGB_8888)
                .compress(Bitmap.CompressFormat.PNG, 100, this)
        }.toByteArray()
        val fakeCallFactory = Call.Factory { request ->
            capturedRequests += request
            object : Call {
                private var executed = false
                private var canceled = false
                override fun request(): Request = request
                override fun execute(): Response {
                    executed = true
                    return Response.Builder()
                        .request(request)
                        .protocol(Protocol.HTTP_1_1)
                        .code(200)
                        .message("OK")
                        .body(pngBytes.toResponseBody("image/png".toMediaType()))
                        .build()
                }
                override fun enqueue(responseCallback: okhttp3.Callback) =
                    responseCallback.onResponse(this, execute())
                override fun cancel() { canceled = true }
                override fun isExecuted(): Boolean = executed
                override fun isCanceled(): Boolean = canceled
                override fun timeout(): Timeout = Timeout.NONE
                override fun clone(): Call = this
            }
        }
        val directExecutor = Executor { runnable -> runnable.run() }
        val loaded = mutableListOf<String>()
        val loader = NativeNotificationArtworkLoader(
            context = context,
            onArtworkLoaded = loaded::add,
            postMain = { it.run() },
            executor = directExecutor,
            callFactoryOverride = fakeCallFactory
        )
        try {
            val boundCoverUri = "https://nas.example.com/dav/work/cover.png#doujin-source=src-1"
            assertEquals("https://nas.example.com:443", artworkOriginKey(boundCoverUri))
            assertEquals("https://nas.example.com/dav/work/cover.png", stripUriFragment(Uri.parse(boundCoverUri)))
            loader.registerRemoteHeaders(boundCoverUri, mapOf("Authorization" to "Basic dXNlcjpwYXNz"))

            val bitmap = loader.loadBitmap(Uri.parse(boundCoverUri)).get(2, TimeUnit.SECONDS)
            assertNotNull(bitmap)
            assertEquals(1, capturedRequests.size)
            assertEquals("https://nas.example.com/dav/work/cover.png", capturedRequests.single().url.toString())
            assertEquals("Basic dXNlcjpwYXNz", capturedRequests.single().header("Authorization"))
            assertEquals(listOf(boundCoverUri), loaded)
        } finally {
            loader.shutdown()
        }
    }
}
