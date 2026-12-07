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
    internal val folderScan = FolderScanOperations(context, documentStorage)
    internal val mediaMetadata = MediaMetadataOperations(context, documentStorage)
    internal val subtitles = SubtitleOperations(context, documentStorage)
    internal val covers = CoverArtworkOperations(context, documentStorage, mediaMetadata)

    fun reconcilePersistedUriPermissions(retainedUris: Set<String>): Map<String, Any> =
        PersistedUriPermissionOperations.reconcile(
            documentStorage.contentResolverForPermissions,
            retainedUris + NativePlaybackStateStore.retainedRecoveryContentUris(context)
        ).toMap()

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
}
