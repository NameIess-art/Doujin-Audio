package com.doujin.audio.storage

import com.doujin.audio.metadata.*
import com.doujin.audio.player.session.NativePlaybackStateStore
import com.doujin.audio.scanner.*
import com.doujin.audio.subtitle.*

import android.content.Context
import android.net.Uri
import android.os.Environment
import android.os.StatFs
import android.provider.DocumentsContract
import java.io.File

internal class FileCacheOperations(private val context: Context) {
    internal val documentStorage = DocumentStorageOperations(context)
    internal val lanDocuments = LanDocumentStreams(documentStorage)
    internal val folderScan = FolderScanOperations(context, documentStorage)
    internal val mediaMetadata = MediaMetadataOperations(context, documentStorage)
    internal val subtitles = SubtitleOperations(context, documentStorage)
    internal val covers = CoverArtworkOperations(context, documentStorage, mediaMetadata)

    fun createImageThumbnail(source: String, destination: String, maxEdge: Int, quality: Int): Boolean =
        writeImageThumbnail(context, source, destination, maxEdge, quality)

    fun discoverWorkSourcePaths(folder: String): List<Map<String, Any?>> {
        val root = documentStorage.resolveDocumentFileForFolderPath(folder)
            ?: throw IllegalStateException("Work directory is unavailable")
        check(root.isDirectory && root.canRead()) { "Work directory is unreadable" }
        val result = ArrayList<Map<String, Any?>>()
        val images = mutableListOf<CoverArtworkOperations.DocumentCandidate>()
        val pending = ArrayDeque<Pair<Uri, String>>()
        pending.add(root.uri to "")
        val projection = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME, DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE, DocumentsContract.Document.COLUMN_LAST_MODIFIED)
        while (pending.isNotEmpty()) {
            check(!Thread.currentThread().isInterrupted) { "Work directory scan cancelled" }
            val (uri, parent) = pending.removeFirst()
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(uri,
                DocumentsContract.getDocumentId(uri))
            val cursor = context.contentResolver.query(children, projection, null, null, null)
                ?: throw IllegalStateException("Work directory query failed")
            cursor.use {
                while (it.moveToNext()) {
                    val name = it.getString(1).orEmpty()
                    if (name.isBlank()) continue
                    val relative = if (parent.isEmpty()) name else "$parent/$name"
                    val child = DocumentsContract.buildDocumentUriUsingTree(uri, it.getString(0))
                    val mime = it.getString(2)
                    val directory = mime == DocumentsContract.Document.MIME_TYPE_DIR
                    val size = if (it.isNull(3)) null else it.getLong(3)
                    val modified = if (it.isNull(4)) null else it.getLong(4)
                    val displayName = MediaNameMetadata.normalizeDisplayName(name)
                    val image = !directory && covers.isImage(displayName, mime)
                    if (image) {
                        images += CoverArtworkOperations.DocumentCandidate(
                            child, name, relative, displayName, size, modified
                        )
                    }
                    result.add(mapOf("path" to child.toString(), "relativePath" to relative,
                        "isDirectory" to directory, "isImage" to image,
                        "displayName" to displayName,
                        "isWorkText" to (!directory && WorkTextDocumentReader.isSupportedWorkDocName(displayName)),
                        "sizeBytes" to size, "modifiedAtMs" to modified))
                    if (directory) pending.add(child to relative)
                }
            }
        }
        covers.rememberWorkImages(root.uri, images)
        return result
    }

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
