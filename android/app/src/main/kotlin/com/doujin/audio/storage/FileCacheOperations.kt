package com.doujin.audio.storage

import com.doujin.audio.metadata.*
import com.doujin.audio.player.session.NativePlaybackStateStore
import com.doujin.audio.scanner.*
import com.doujin.audio.subtitle.*

import android.content.Context
import android.net.Uri
import android.os.Environment
import android.os.StatFs
import java.io.File

internal class FileCacheOperations(private val context: Context) {
    internal val documentStorage = DocumentStorageOperations(context)
    private val folderScan = FolderScanOperations(context, documentStorage)
    private val mediaMetadata = MediaMetadataOperations(context, documentStorage)
    private val subtitles = SubtitleOperations(context, documentStorage)
    private val covers = CoverArtworkOperations(context, documentStorage, mediaMetadata)

    fun cacheFromUri(uri: String, name: String, index: Int): String =
        documentStorage.cacheFromUri(uri, name, index)

    fun scanFolder(
        folder: String,
        observer: FolderScanObserver = NoopFolderScanObserver,
        collectTracks: Boolean = true
    ): ScanFolderResult = folderScan.scanFolder(folder, observer, collectTracks)

    fun listChildFolders(folder: String): List<String> = documentStorage.listChildFolders(folder)

    fun renameDocumentTarget(path: String, name: String, preserveExtension: Boolean = false): HashMap<String, String> =
        documentStorage.renameDocumentTarget(path, name, preserveExtension)

    fun reconcilePersistedUriPermissions(retainedUris: Set<String>): Map<String, Any> =
        PersistedUriPermissionOperations.reconcile(
            documentStorage.contentResolverForPermissions,
            retainedUris + NativePlaybackStateStore.retainedRecoveryContentUris(context)
        ).toMap()

    fun readJsonDocument(
        locationKind: String,
        basePath: String,
        name: String
    ): Map<String, Any?> = documentStorage.readJsonDocument(locationKind, basePath, name)

    fun writeJsonDocument(
        locationKind: String,
        basePath: String,
        name: String,
        bytes: ByteArray,
        mode: String,
        expectedRevision: String?
    ): Map<String, Any?> = documentStorage.writeJsonDocument(
        locationKind,
        basePath,
        name,
        bytes,
        mode,
        expectedRevision
    )

    fun deleteJsonDocument(
        locationKind: String,
        basePath: String,
        name: String,
        expectedRevision: String
    ): Map<String, Any?> = documentStorage.deleteJsonDocument(
        locationKind,
        basePath,
        name,
        expectedRevision
    )

    internal fun contentUriToFilePath(uri: String): String? =
        documentStorage.contentUriToFilePath(uri)

    fun writeFileBytesToFolder(
        folder: String,
        name: String,
        bytes: ByteArray,
        mimeType: String?
    ): Map<String, String>? {
        val savedUri = documentStorage.writeFileBytesToFolder(folder, name, bytes, mimeType)
            ?: return null
        val cachedPath = covers.cacheUri(Uri.parse(savedUri), name, "$folder/$name")
            ?: return null
        return mapOf("path" to cachedPath, "sourcePath" to savedUri)
    }

    fun ensureFolderPath(folder: String, relativePath: String, overwrite: Boolean): String? =
        documentStorage.ensureFolderPath(folder, relativePath, overwrite)

    fun documentPathExists(path: String): Boolean = documentStorage.documentPathExists(path)

    fun resolveDocumentFileSystemPath(path: String): String? =
        documentStorage.contentUriToFilePath(path)

    fun copyFileToFolder(
        sourcePath: String,
        folder: String,
        relativePath: String,
        overwrite: Boolean
    ): Boolean = documentStorage.copyFileToFolder(sourcePath, folder, relativePath, overwrite)

    fun deleteDocumentPath(path: String): Boolean = documentStorage.deleteDocumentPath(path)

    fun resolveTrackSubtitle(path: String, groupKey: String?): HashMap<String, String>? =
        subtitles.resolve(path, groupKey)

    fun listTrackSubtitles(trackPath: String, groupKey: String?): List<HashMap<String, String>> =
        subtitles.list(trackPath, groupKey)

    fun checkTrackSubtitles(tracks: List<Pair<String, String>>): List<String> =
        subtitles.check(tracks)

    fun writeTrackSubtitle(
        trackPath: String, groupKey: String?, extension: String,
        bytes: ByteArray, sourcePath: String?, overwrite: Boolean, createNew: Boolean = false, fileNameSuffix: String? = null
    ): String = subtitles.write(trackPath, groupKey, extension, bytes, sourcePath, overwrite, createNew, fileNameSuffix)

    fun writeTrackSubtitle(path: String, bytes: ByteArray): Boolean =
        documentStorage.writeFileBytes(path, bytes)

    fun writeTranscribedSubtitle(
        trackPath: String, groupKey: String?, bytes: ByteArray,
        primaryPath: String?, primaryRevision: String?
    ): String = subtitles.writeTranscription(trackPath, groupKey, bytes, primaryPath, primaryRevision)

    fun resolveMediaDurationMs(source: String): Long? = mediaMetadata.resolveDurationMs(source)

    fun resolveTrackCover(path: String, groupKey: String?, rootFolder: String?): String? =
        covers.resolve(path, groupKey, rootFolder)

    fun resolveVideoFrame(path: String, modifiedAtMs: Long?): String? =
        mediaMetadata.resolveVideoFrame(path, modifiedAtMs)

    fun discoverRootImages(
        path: String,
        groupKey: String?,
        rootFolder: String?,
        recursive: Boolean,
        preferredOnly: Boolean = false
    ): List<Map<String, String>> =
        covers.discover(path, groupKey, rootFolder, recursive, preferredOnly)

    fun storageUsage(): Map<String, Any> {
        val primary = Environment.getExternalStorageDirectory()
        val stats = StatFs(primary.absolutePath)
        val canonicalPrimary = primary.canonicalFile
        val roots = linkedSetOf(primary.absolutePath, canonicalPrimary.path)
        if (Environment.isExternalStorageEmulated(primary)) {
            // Emulated shared storage and persistent imports use internal storage.
            roots.add(context.filesDir.absolutePath)
            roots.add(context.filesDir.canonicalPath)
            roots.add(context.cacheDir.absolutePath)
            roots.add(context.cacheDir.canonicalPath)
        }
        for (alias in listOf(File("/sdcard"), File("/storage/self/primary"))) {
            if (alias.canonicalFile == canonicalPrimary) roots.add(alias.path)
        }
        roots.add("content://com.android.externalstorage.documents/tree/primary%3A")
        return hashMapOf(
            "totalBytes" to stats.totalBytes,
            "availableBytes" to stats.availableBytes,
            "storageRoots" to roots.toList(),
        )
    }

    fun discoverWorkTexts(folder: String): List<Map<String, String>> =
        documentStorage.discoverWorkTexts(folder)

    fun readDocumentBytes(path: String): ByteArray? =
        documentStorage.readDocumentBytes(path)
}
