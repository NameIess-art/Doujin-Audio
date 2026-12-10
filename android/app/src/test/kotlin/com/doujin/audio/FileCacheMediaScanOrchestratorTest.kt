package com.doujin.audio

import android.net.Uri
import com.doujin.audio.scanner.*

import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], manifest = Config.NONE)
class FileCacheMediaScanOrchestratorTest {
    @Test
    fun `filesystem scan forwards discovered tracks to observer`() {
        val root = Files.createTempDirectory("doujin-scan-test").toFile()
        val observed = mutableListOf<String>()
        try {
            val orchestrator = FileCacheMediaScanOrchestrator(
                resolveContentUri = { null },
                contentUriToFilePath = { null },
                scanDocumentTree = { _, _, _ -> error("unexpected document scan") },
                scanFileSystemAsDocumentTree = { _, _, _, _ ->
                    error("unexpected document filesystem scan")
                },
                scanFileSystem = { _, output, observer ->
                    repeat(240) { index ->
                        val track = track("${root.path}/$index.mp3")
                        observer.onEntryProcessed()
                        output.remember(track, observer)
                    }
                    0
                },
                scanMediaStore = { _, _, _ -> error("unexpected fallback") }
            )

            val result = orchestrator.scanFolder(
                root.path,
                observer(observed = observed)
            )

            assertEquals(240, observed.size)
            assertEquals(240, result.tracks.size)
            assertTrue(result.complete)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun `streaming scan emits unique tracks without collecting result objects`() {
        val root = Files.createTempDirectory("doujin-scan-streaming").toFile()
        var observedCount = 0
        try {
            val orchestrator = FileCacheMediaScanOrchestrator(
                resolveContentUri = { null },
                contentUriToFilePath = { null },
                scanDocumentTree = { _, _, _ -> error("unexpected document scan") },
                scanFileSystemAsDocumentTree = { _, _, _, _ ->
                    error("unexpected document filesystem scan")
                },
                scanFileSystem = { _, output, observer ->
                    repeat(100_000) { index ->
                        val track = track("${root.path}/$index.mp3")
                        output.remember(track, observer)
                        output.remember(track, observer)
                    }
                    0
                },
                scanMediaStore = { _, _, _ -> error("unexpected fallback") }
            )

            val result = orchestrator.scanFolder(
                root.path,
                observer = object : FolderScanObserver {
                    override fun onTrack(track: ScannedTrack) {
                        observedCount++
                    }
                },
                collectTracks = false
            )

            assertEquals(100_000, observedCount)
            assertTrue(result.tracks.isEmpty())
            assertTrue(result.complete)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun `cancelled filesystem scan does not continue to media store fallback`() {
        val root = Files.createTempDirectory("doujin-scan-cancel").toFile()
        var cancelled = false
        var mediaStoreCalled = false
        try {
            val orchestrator = FileCacheMediaScanOrchestrator(
                resolveContentUri = { null },
                contentUriToFilePath = { null },
                scanDocumentTree = { _, _, _ -> error("unexpected document scan") },
                scanFileSystemAsDocumentTree = { _, _, _, _ ->
                    error("unexpected document filesystem scan")
                },
                scanFileSystem = { _, _, _ ->
                    cancelled = true
                    0
                },
                scanMediaStore = { _, _, _ ->
                    mediaStoreCalled = true
                    0
                }
            )

            val result = orchestrator.scanFolder(
                root.path,
                observer(isCancelled = { cancelled })
            )

            assertFalse(mediaStoreCalled)
            assertFalse(result.complete)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun `empty SAF directory completes without falling back to filesystem or media store`() {
        val root = Files.createTempDirectory("doujin-saf-empty").toFile()
        val safUri = "content://com.android.externalstorage.documents/tree/primary%3AMusic"
        try {
            val orchestrator = FileCacheMediaScanOrchestrator(
                resolveContentUri = { Uri.parse(it) },
                contentUriToFilePath = { root.path },
                scanDocumentTree = { _, _, _ -> 0 },
                scanFileSystemAsDocumentTree = { _, _, _, _ ->
                    error("unexpected filesystem fallback for complete empty SAF folder")
                },
                scanFileSystem = { _, _, _ -> error("unexpected direct filesystem scan") },
                scanMediaStore = { _, _, _ -> error("unexpected media store fallback") }
            )

            val result = orchestrator.scanFolder(safUri, observer())

            assertTrue(result.tracks.isEmpty())
            assertEquals(0, result.failureCount)
            assertTrue(result.complete)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun `successful filesystem fallback after SAF failure reports zero failures`() {
        val root = Files.createTempDirectory("doujin-saf-fallback-ok").toFile()
        val safUri = "content://com.android.externalstorage.documents/tree/primary%3AMusic"
        try {
            val orchestrator = FileCacheMediaScanOrchestrator(
                resolveContentUri = { Uri.parse(it) },
                contentUriToFilePath = { root.path },
                scanDocumentTree = { _, _, _ -> 1 },
                scanFileSystemAsDocumentTree = { _, _, output, observer ->
                    output.remember(track("${root.path}/01.mp3"), observer)
                    0
                },
                scanFileSystem = { _, _, _ -> error("unexpected direct filesystem scan") },
                scanMediaStore = { _, _, _ -> error("unexpected media store fallback") }
            )

            val result = orchestrator.scanFolder(safUri, observer())

            assertEquals(1, result.tracks.size)
            assertEquals(0, result.failureCount)
            assertTrue(result.complete)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun `empty media store result after SAF and filesystem failures stays incomplete`() {
        val root = Files.createTempDirectory("doujin-saf-fallback-fail").toFile()
        val safUri = "content://com.android.externalstorage.documents/tree/primary%3AMusic"
        try {
            val orchestrator = FileCacheMediaScanOrchestrator(
                resolveContentUri = { Uri.parse(it) },
                contentUriToFilePath = { root.path },
                scanDocumentTree = { _, _, _ -> 1 },
                scanFileSystemAsDocumentTree = { _, _, _, _ -> 1 },
                scanFileSystem = { _, _, _ -> error("unexpected direct filesystem scan") },
                scanMediaStore = { _, _, _ -> 0 }
            )

            val result = orchestrator.scanFolder(safUri, observer())

            assertTrue(result.tracks.isEmpty())
            assertEquals(2, result.failureCount)
            assertFalse(result.complete)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun `empty direct filesystem folder completes without falling back to media store`() {
        val root = Files.createTempDirectory("doujin-fs-empty").toFile()
        try {
            val orchestrator = FileCacheMediaScanOrchestrator(
                resolveContentUri = { null },
                contentUriToFilePath = { null },
                scanDocumentTree = { _, _, _ -> error("unexpected document scan") },
                scanFileSystemAsDocumentTree = { _, _, _, _ ->
                    error("unexpected document filesystem scan")
                },
                scanFileSystem = { _, _, _ -> 0 },
                scanMediaStore = { _, _, _ -> error("unexpected media store fallback") }
            )

            val result = orchestrator.scanFolder(root.path, observer())

            assertTrue(result.tracks.isEmpty())
            assertEquals(0, result.failureCount)
            assertTrue(result.complete)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun `media store fallback finds tracks without claiming a failed listing is complete`() {
        val root = Files.createTempDirectory("doujin-fs-mediastore-ok").toFile()
        try {
            val orchestrator = FileCacheMediaScanOrchestrator(
                resolveContentUri = { null },
                contentUriToFilePath = { null },
                scanDocumentTree = { _, _, _ -> error("unexpected document scan") },
                scanFileSystemAsDocumentTree = { _, _, _, _ ->
                    error("unexpected document filesystem scan")
                },
                scanFileSystem = { _, _, _ -> 1 },
                scanMediaStore = { _, output, observer ->
                    output.remember(track("content://media/external/file/42"), observer)
                    0
                }
            )

            val result = orchestrator.scanFolder(root.path, observer())

            assertEquals(1, result.tracks.size)
            assertEquals(1, result.failureCount)
            assertFalse(result.complete)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun `missing direct filesystem folder stays incomplete when media store finds nothing`() {
        val missing = Files.createTempDirectory("doujin-fs-missing").toFile()
        missing.deleteRecursively()
        val orchestrator = FileCacheMediaScanOrchestrator(
            resolveContentUri = { null },
            contentUriToFilePath = { null },
            scanDocumentTree = { _, _, _ -> error("unexpected document scan") },
            scanFileSystemAsDocumentTree = { _, _, _, _ ->
                error("unexpected document filesystem scan")
            },
            scanFileSystem = { _, _, _ -> error("unexpected filesystem scan") },
            scanMediaStore = { _, _, _ -> 0 }
        )

        val result = orchestrator.scanFolder(missing.path, observer())

        assertTrue(result.tracks.isEmpty())
        assertEquals(1, result.failureCount)
        assertFalse(result.complete)
    }

    private fun observer(
        observed: MutableList<String> = mutableListOf(),
        isCancelled: () -> Boolean = { false }
    ): FolderScanObserver = object : FolderScanObserver {
        override fun isCancelled(): Boolean = isCancelled()

        override fun onTrack(track: ScannedTrack) {
            observed.add(track.path)
        }
    }

    private fun track(path: String) = ScannedTrack(
        path = path,
        title = path.substringAfterLast('/'),
        groupKey = path.substringBeforeLast('/'),
        groupTitle = "test",
        groupSubtitle = "test"
    )
}
