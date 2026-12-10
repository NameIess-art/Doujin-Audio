package com.doujin.audio.scanner

import android.net.Uri
import java.io.File

internal class ScanTrackAccumulator(
    private val collectTracks: Boolean
) {
    private val tracksByPath = if (collectTracks) {
        linkedMapOf<String, ScannedTrack>()
    } else {
        null
    }
    private val seenPaths = if (collectTracks) null else hashSetOf<String>()

    val isNotEmpty: Boolean
        get() = tracksByPath?.isNotEmpty() ?: seenPaths!!.isNotEmpty()

    fun remember(track: ScannedTrack, observer: FolderScanObserver) {
        val added = if (tracksByPath != null) {
            tracksByPath.putIfAbsent(track.path, track) == null
        } else {
            seenPaths!!.add(track.path)
        }
        if (added) observer.onTrack(track)
    }

    fun resultTracks(): List<ScannedTrack> =
        tracksByPath?.values?.toList() ?: emptyList()
}

internal class FileCacheMediaScanOrchestrator(
    private val resolveContentUri: (String) -> Uri?,
    private val contentUriToFilePath: (String) -> String?,
    private val scanDocumentTree: (
        Uri,
        ScanTrackAccumulator,
        FolderScanObserver
    ) -> Int,
    private val scanFileSystemAsDocumentTree: (
        Uri,
        File,
        ScanTrackAccumulator,
        FolderScanObserver
    ) -> Int,
    private val scanFileSystem: (
        File,
        ScanTrackAccumulator,
        FolderScanObserver
    ) -> Int,
    private val scanMediaStore: (
        String,
        ScanTrackAccumulator,
        FolderScanObserver
    ) -> Int
) {
    fun scanFolder(
        folder: String,
        observer: FolderScanObserver,
        collectTracks: Boolean = true
    ): ScanFolderResult {
        val tracks = ScanTrackAccumulator(collectTracks)
        val folderTrimmed = folder.trim()
        val uri = resolveContentUri(folderTrimmed)
        observer.onStage("preparing")

        if (uri != null) {
            observer.onStage("enumerating")
            val docFailures = scanDocumentTree(uri, tracks, observer)
            if (observer.isCancelled() || docFailures == 0 || tracks.isNotEmpty) {
                return result(tracks, docFailures, observer)
            }

            // Some ROMs keep a renamed directory readable before its SAF URI
            // becomes queryable, so direct scanning remains the compatibility fallback.
            val filePath = contentUriToFilePath(folderTrimmed)
            if (filePath != null) {
                val root = File(filePath)
                if (root.exists() && root.isDirectory) {
                    val fsFailures = scanFileSystemAsDocumentTree(uri, root, tracks, observer)
                    if (observer.isCancelled() || fsFailures == 0 || tracks.isNotEmpty) {
                        return result(tracks, fsFailures, observer)
                    }
                    val mediaStoreFailures = scanMediaStore(filePath, tracks, observer)
                    if (observer.isCancelled()) {
                        return result(tracks, mediaStoreFailures, observer)
                    }
                    if (mediaStoreFailures == 0 && tracks.isNotEmpty) {
                        return result(tracks, 0, observer)
                    }
                    return result(tracks, docFailures + fsFailures + mediaStoreFailures, observer)
                }
            }
            return result(tracks, docFailures, observer)
        }

        val root = File(folderTrimmed)
        if (root.exists() && root.isDirectory) {
            observer.onStage("enumerating")
            val fsFailures = scanFileSystem(root, tracks, observer)
            if (observer.isCancelled() || fsFailures == 0 || tracks.isNotEmpty) {
                return result(tracks, fsFailures, observer)
            }
            val mediaStoreFailures = scanMediaStore(folderTrimmed, tracks, observer)
            if (observer.isCancelled()) {
                return result(tracks, mediaStoreFailures, observer)
            }
            if (mediaStoreFailures == 0 && tracks.isNotEmpty) {
                return result(tracks, 0, observer)
            }
            return result(tracks, fsFailures + mediaStoreFailures, observer)
        }

        var failureCount = 1
        if (!observer.isCancelled()) {
            failureCount += scanMediaStore(folderTrimmed, tracks, observer)
        }
        return result(tracks, failureCount, observer)
    }

    private fun result(
        tracks: ScanTrackAccumulator,
        failureCount: Int,
        observer: FolderScanObserver
    ): ScanFolderResult {
        return ScanFolderResult(
            tracks = tracks.resultTracks(),
            failureCount = failureCount,
            complete = failureCount == 0 && !observer.isCancelled()
        )
    }
}
