package com.doujin.audio

import android.app.Activity
import android.os.CancellationSignal
import android.os.Looper
import com.doujin.audio.channel.ChannelErrorCodes
import com.doujin.audio.channel.FileCacheMethodHandler
import com.doujin.audio.channel.FileCacheMethods
import com.doujin.audio.channel.FileCacheTaskExecutor
import com.doujin.audio.scanner.FileCacheScanEventCodec
import com.doujin.audio.scanner.FileCacheScanStreamHandler
import com.doujin.audio.scanner.FolderScanObserver
import com.doujin.audio.scanner.FolderScanTask
import com.doujin.audio.scanner.scanFolderQuery
import com.doujin.audio.storage.FileCacheOperations
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], manifest = Config.NONE)
class FileCacheMethodHandlerTest {
    @Test
    fun `cancelling a provider query releases the scan worker without failure`() {
        val signal = CancellationSignal()
        val task = FolderScanTask("generation", cancellationSignal = signal)
        val observer = object : FolderScanObserver {
            override val cancellationSignal = signal
            override fun isCancelled() = task.cancelled
        }
        val waiting = CountDownLatch(1)
        val executor = Executors.newSingleThreadExecutor()
        try {
            val cancelled = CountDownLatch(1)
            val first = executor.submit<Int> {
                scanFolderQuery({ received ->
                    checkNotNull(received)
                    check(received === signal)
                    received.setOnCancelListener { cancelled.countDown() }
                    waiting.countDown()
                    check(cancelled.await(2, TimeUnit.SECONDS))
                    received.throwIfCanceled()
                    error("The cancelled query returned normally")
                }, observer) { error("A cancelled query consumed a cursor") }
            }
            assertTrue(waiting.await(2, TimeUnit.SECONDS))
            val next = executor.submit<Int> { 42 }
            task.cancel()
            assertTrue(signal.isCanceled)
            assertEquals(0, first.get(2, TimeUnit.SECONDS))
            assertEquals(42, next.get(2, TimeUnit.SECONDS))
        } finally {
            task.cancel()
            executor.shutdownNow()
        }
    }

    @Test
    fun `queued PDF staging is cancellable without occupying an interactive worker`() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val operations = FileCacheOperations(activity.applicationContext)
        val scanStream = FileCacheScanStreamHandler(activity, operations)
        val executor = FileCacheTaskExecutor()
        val handler = FileCacheMethodHandler(
            operations = operations,
            scanStreamHandler = scanStream,
            taskExecutor = executor,
            launchExportFile = { _, _, _, _ -> },
            launchPickAudioFiles = {},
            launchPickAudioFolder = {}
        )
        val transferStarted = CountDownLatch(1)
        val finishTransfer = CountDownLatch(1)
        val stagingFinished = CountDownLatch(1)
        var stagingResult: Map<*, *>? = null
        fun call(method: String, args: Map<String, String>, onResult: (Map<*, *>) -> Unit) {
            handler.onMethodCall(MethodCall(method, args), object : MethodChannel.Result {
                override fun success(value: Any?) = onResult(value as Map<*, *>)
                override fun error(code: String, message: String?, details: Any?) = error("Envelope expected")
                override fun notImplemented() = error("Known method expected")
            })
        }
        try {
            assertTrue(executor.submitTransfer({
                transferStarted.countDown()
                check(finishTransfer.await(5, TimeUnit.SECONDS))
            }, {}))
            assertTrue(transferStarted.await(3, TimeUnit.SECONDS))
            val destination = File(activity.cacheDir, "doujin_work_pdf_cancel/document.pdf")
            call(FileCacheMethods.STAGE_WORK_PDF, mapOf(
                "path" to "content://pdf.test/document/manual.pdf",
                "destination" to destination.absolutePath
            )) {
                stagingResult = it
                stagingFinished.countDown()
            }
            call(FileCacheMethods.CANCEL_WORK_PDF, mapOf("destination" to destination.absolutePath)) {
                assertEquals(true, it["ok"])
            }
            val interactive = CountDownLatch(1)
            call(FileCacheMethods.DOCUMENT_PATH_EXISTS, mapOf("path" to "/nonexistent")) {
                interactive.countDown()
            }
            assertTrue(interactive.await(3, TimeUnit.SECONDS))
            assertEquals(1L, stagingFinished.count)
            finishTransfer.countDown()
            assertTrue(stagingFinished.await(3, TimeUnit.SECONDS))
            assertEquals("document_read_cancelled", stagingResult?.get("errorCode"))
            assertEquals(false, destination.exists())
        } finally {
            finishTransfer.countDown()
            handler.shutdown()
            scanStream.shutdown()
            executor.shutdownNow()
        }
    }

    @Test
    fun `startFolderScan rejects non-positive chunkSize and outer catch wraps sync errors`() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val operations = FileCacheOperations(activity.applicationContext)
        val scanStream = FileCacheScanStreamHandler(activity, operations)
        val executor = FileCacheTaskExecutor()
        val handler = FileCacheMethodHandler(
            operations = operations,
            scanStreamHandler = scanStream,
            taskExecutor = executor,
            launchExportFile = { _, _, _, _ -> throw IllegalStateException("export unavailable") },
            launchPickAudioFiles = {},
            launchPickAudioFolder = {}
        )
        try {
            fun invoke(method: String, args: Any?): Map<*, *> {
                var response: Any? = null
                val result = object : MethodChannel.Result {
                    override fun success(value: Any?) { response = value }
                    override fun error(code: String, message: String?, details: Any?) = error("Envelope expected")
                    override fun notImplemented() = error("Known method expected")
                }
                handler.onMethodCall(MethodCall(method, args), result)
                return response as Map<*, *>
            }

            for (method in listOf(FileCacheMethods.CREATE_ARCHIVE_ENTRY, FileCacheMethods.ROLLBACK_ARCHIVE_ENTRY)) {
                val response = invoke(method, emptyMap<String, Any>())
                assertEquals(ChannelErrorCodes.INVALID_ARGUMENT, response["errorCode"])
            }
            for (badSize in listOf(0, -10)) {
                val resp = invoke(
                    FileCacheMethods.START_FOLDER_SCAN,
                    mapOf(
                        "taskId" to "t1",
                        "generationId" to "g1",
                        "folder" to "/music",
                        "chunkSize" to badSize
                    )
                )
                assertEquals(false, resp["ok"])
                assertEquals(ChannelErrorCodes.INVALID_ARGUMENT, resp["errorCode"])
            }

            val syncErr = invoke(
                FileCacheMethods.EXPORT_FILE,
                mapOf("sourcePath" to "/a.mp3", "fileName" to "a.mp3", "mimeType" to "audio/mpeg")
            )
            assertEquals(false, syncErr["ok"])
            assertEquals(ChannelErrorCodes.PLATFORM_ERROR, syncErr["errorCode"])

            // W6-C-06: JSON document validation must fail synchronously with invalid_argument.
            val missingRevision = invoke(
                FileCacheMethods.WRITE_JSON_DOCUMENT,
                mapOf(
                    "locationKind" to "folderChild",
                    "basePath" to "content://provider/tree/root",
                    "name" to "meta.json",
                    "bytes" to "{}".toByteArray(),
                    "mode" to "replaceIfRevision"
                )
            )
            assertEquals(false, missingRevision["ok"])
            assertEquals(ChannelErrorCodes.INVALID_ARGUMENT, missingRevision["errorCode"])

            val badMode = invoke(
                FileCacheMethods.WRITE_JSON_DOCUMENT,
                mapOf(
                    "locationKind" to "folderChild",
                    "basePath" to "content://provider/tree/root",
                    "name" to "meta.json",
                    "bytes" to "{}".toByteArray(),
                    "mode" to "overwrite"
                )
            )
            assertEquals(false, badMode["ok"])
            assertEquals(ChannelErrorCodes.INVALID_ARGUMENT, badMode["errorCode"])

            val badLocation = invoke(
                FileCacheMethods.READ_JSON_DOCUMENT,
                mapOf(
                    "locationKind" to "unknownKind",
                    "basePath" to "content://provider/tree/root",
                    "name" to "meta.json"
                )
            )
            assertEquals(false, badLocation["ok"])
            assertEquals(ChannelErrorCodes.INVALID_ARGUMENT, badLocation["errorCode"])

            // W6-C-01: Empty synthetic SAF delete path must return invalid_argument synchronously.
            for (badDeletePath in listOf("content://provider/tree/root::", "content://provider/tree/root::///")) {
                val badDelete = invoke(
                    FileCacheMethods.DELETE_DOCUMENT_PATH,
                    mapOf("path" to badDeletePath)
                )
                assertEquals(false, badDelete["ok"])
                assertEquals(ChannelErrorCodes.INVALID_ARGUMENT, badDelete["errorCode"])
            }
        } finally {
            handler.shutdown()
            scanStream.shutdown()
            executor.shutdownNow()
        }
    }

    @Test
    fun `in-flight async task completing after shutdown receives unavailable envelope`() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val operations = FileCacheOperations(activity.applicationContext)
        val scanStream = FileCacheScanStreamHandler(activity, operations)
        val executor = FileCacheTaskExecutor()
        val handler = FileCacheMethodHandler(
            operations = operations,
            scanStreamHandler = scanStream,
            taskExecutor = executor,
            launchExportFile = { _, _, _, _ -> },
            launchPickAudioFiles = {},
            launchPickAudioFolder = {}
        )
        try {
            var response: Any? = null
            val delivered = CountDownLatch(1)
            val result = object : MethodChannel.Result {
                override fun success(value: Any?) { response = value; delivered.countDown() }
                override fun error(code: String, message: String?, details: Any?) = error("Envelope expected")
                override fun notImplemented() = error("Known method expected")
            }
            handler.onMethodCall(
                MethodCall(FileCacheMethods.DOCUMENT_PATH_EXISTS, mapOf("path" to "/nonexistent")),
                result
            )
            // Shut down immediately so delivery observes closed == true.
            handler.shutdown()

            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(3)
            while (delivered.count > 0 && System.nanoTime() < deadline) {
                shadowOf(Looper.getMainLooper()).idle()
                Thread.sleep(10)
            }
            assertEquals(0L, delivered.count)
            val envelope = response as Map<*, *>
            assertEquals(false, envelope["ok"])
            assertEquals(ChannelErrorCodes.SERVICE_UNAVAILABLE, envelope["errorCode"])
        } finally {
            handler.shutdown()
            scanStream.shutdown()
            executor.shutdownNow()
        }
    }

    @Test
    fun `folder scan stream times out unacknowledged chunk and reports error without deadlocking`() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val tempDir = File(activity.cacheDir, "scan-timeout-test").apply {
            deleteRecursively()
            mkdirs()
        }
        repeat(25) { index ->
            File(tempDir, "track_$index.mp3").writeBytes(byteArrayOf(0))
        }
        val operations = FileCacheOperations(activity.applicationContext)
        val scanStream = FileCacheScanStreamHandler(
            activity = activity,
            operations = operations,
            chunkAckTimeoutMs = 50L
        )
        val events = CopyOnWriteArrayList<Map<*, *>>()
        val failedLatch = CountDownLatch(1)
        try {
            scanStream.onListen(
                mapOf("generationId" to "gen-timeout"),
                object : EventChannel.EventSink {
                    override fun success(event: Any?) {
                        val map = decodeScanEvent(event)
                        events += map
                        if (map["eventType"] == "failed") {
                            failedLatch.countDown()
                        }
                    }

                    override fun error(errorCode: String?, errorMessage: String?, errorDetails: Any?) = Unit
                    override fun endOfStream() = Unit
                }
            )
            assertTrue(
                scanStream.startFolderScan(
                    "task-1",
                    "gen-timeout",
                    tempDir.absolutePath.replace('\\', '/'),
                    20
                )
            )

            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
            while (failedLatch.count > 0 && System.nanoTime() < deadline) {
                shadowOf(Looper.getMainLooper()).idle()
                Thread.sleep(15)
            }
            assertEquals(0L, failedLatch.count)
            assertEquals("started", events.first()["eventType"])
            val chunk = events.first { it["eventType"] == "chunk" }
            assertEquals(1L, chunk["chunkSequence"])
            assertEquals(20, (chunk["tracks"] as List<*>).size)
            val failedEvent = events.first { it["eventType"] == "failed" }
            assertTrue(events.indexOf(chunk) < events.indexOf(failedEvent))
            assertEquals("scan_ack_timeout", failedEvent["errorCode"])
        } finally {
            scanStream.shutdown()
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun `folder scan stream cancels task immediately when event sink throws`() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val tempDir = File(activity.cacheDir, "scan-sink-error-test").apply {
            deleteRecursively()
            mkdirs()
        }
        repeat(25) { index ->
            File(tempDir, "track_$index.mp3").writeBytes(byteArrayOf(0))
        }
        val operations = FileCacheOperations(activity.applicationContext)
        val scanStream = FileCacheScanStreamHandler(
            activity = activity,
            operations = operations,
            chunkAckTimeoutMs = 10_000L
        )
        val chunkThrown = CountDownLatch(1)
        try {
            scanStream.onListen(
                mapOf("generationId" to "gen-err"),
                object : EventChannel.EventSink {
                    override fun success(event: Any?) {
                        val map = decodeScanEvent(event)
                        if (map["eventType"] == "chunk") {
                            chunkThrown.countDown()
                            throw IllegalStateException("detached sink")
                        }
                    }

                    override fun error(errorCode: String?, errorMessage: String?, errorDetails: Any?) = Unit
                    override fun endOfStream() = Unit
                }
            )
            assertTrue(
                scanStream.startFolderScan(
                    "task-err",
                    "gen-err",
                    tempDir.absolutePath.replace('\\', '/'),
                    20
                )
            )

            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(3)
            while (chunkThrown.count > 0 && System.nanoTime() < deadline) {
                shadowOf(Looper.getMainLooper()).idle()
                Thread.sleep(15)
            }
            assertEquals(0L, chunkThrown.count)

            // Worker should exit promptly (< 2s, far below the 10s ack timeout) so a second task can start.
            val startedSecond = run {
                val retryDeadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(3)
                var ok = false
                while (!ok && System.nanoTime() < retryDeadline) {
                    shadowOf(Looper.getMainLooper()).idle()
                    ok = scanStream.startFolderScan(
                        "task-after-err",
                        "gen-err",
                        tempDir.absolutePath.replace('\\', '/'),
                        20
                    )
                    if (!ok) Thread.sleep(15)
                }
                ok
            }
            assertTrue(startedSecond)
        } finally {
            scanStream.shutdown()
            tempDir.deleteRecursively()
        }
    }

    private fun decodeScanEvent(event: Any?): Map<*, *> {
        val envelope = FileCacheScanEventCodec.encodeSuccessEnvelope(event).duplicate()
        envelope.flip()
        return StandardMethodCodec.INSTANCE.decodeEnvelope(envelope) as Map<*, *>
    }
}
