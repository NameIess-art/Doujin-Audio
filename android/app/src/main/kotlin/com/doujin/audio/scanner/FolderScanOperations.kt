package com.doujin.audio.scanner

import com.doujin.audio.metadata.*
import com.doujin.audio.storage.*

import android.content.ContentUris
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.os.CancellationSignal
import android.os.Environment
import android.provider.MediaStore
import android.provider.DocumentsContract
import androidx.documentfile.provider.DocumentFile
import java.io.File
import java.util.ArrayDeque

internal data class MediaStoreFolderQuery(
    val selection: String?,
    val selectionArgs: List<String>,
    val directoryFilter: String
)

internal fun mediaStoreFolderQuery(
    sdkInt: Int,
    folder: String,
    primaryExternalStorageRoot: String
): MediaStoreFolderQuery {
    val normalizedFolder = normalizeMediaStorePath(folder)
    if (sdkInt >= Build.VERSION_CODES.Q) {
        val normalizedRoot = normalizeMediaStorePath(primaryExternalStorageRoot)
        val relativeFolder = when {
            normalizedFolder.equals(normalizedRoot, ignoreCase = true) -> ""
            normalizedRoot.isNotEmpty() && normalizedFolder.startsWith(
                "$normalizedRoot/",
                ignoreCase = true
            ) -> normalizedFolder.substring(normalizedRoot.length + 1)
            else -> normalizedFolder.trimStart('/')
        }.trim('/')
        if (relativeFolder.isEmpty()) {
            return MediaStoreFolderQuery(
                selection = null,
                selectionArgs = emptyList(),
                directoryFilter = ""
            )
        }
        val exactPath = "$relativeFolder/"
        val descendantPath = "${escapeSqlLikeArgument(relativeFolder)}/%"
        return MediaStoreFolderQuery(
            selection = "${MediaStore.Files.FileColumns.RELATIVE_PATH} = ? OR " +
                "${MediaStore.Files.FileColumns.RELATIVE_PATH} LIKE ? ESCAPE '\\'",
            selectionArgs = listOf(exactPath, descendantPath),
            directoryFilter = relativeFolder
        )
    }

    if (normalizedFolder.isEmpty()) {
        return MediaStoreFolderQuery(
            selection = null,
            selectionArgs = emptyList(),
            directoryFilter = ""
        )
    }
    @Suppress("DEPRECATION")
    return MediaStoreFolderQuery(
        selection = "${MediaStore.Files.FileColumns.DATA} LIKE ? ESCAPE '\\'",
        selectionArgs = listOf("${escapeSqlLikeArgument(normalizedFolder)}/%"),
        directoryFilter = normalizedFolder
    )
}

internal fun mediaStoreDirectoryMatches(directory: String, folder: String): Boolean {
    if (folder.isBlank()) return true
    val normalizedDirectory = normalizeMediaStorePath(directory)
    val normalizedFolder = normalizeMediaStorePath(folder)
    return normalizedDirectory.equals(normalizedFolder, ignoreCase = true) ||
        normalizedDirectory.startsWith("$normalizedFolder/", ignoreCase = true)
}

private fun normalizeMediaStorePath(value: String): String =
    value.trim().replace('\\', '/').trimEnd('/')

private fun escapeSqlLikeArgument(value: String): String = value
    .replace("\\", "\\\\")
    .replace("%", "\\%")
    .replace("_", "\\_")

internal data class ScannedDocument(
    val id: String,
    val name: String,
    val mime: String,
    val size: Long?,
    val modifiedAt: Long?
)

internal fun scanDocumentChildren(
    query: (CancellationSignal?) -> Cursor?,
    observer: FolderScanObserver,
    onDocument: (ScannedDocument) -> Unit
): Int {
    var incomplete = false
    val queryFailures = scanFolderQuery(query, observer) {
        val extras = runCatching { it.extras }.getOrNull()
        if (extras?.getBoolean(DocumentsContract.EXTRA_LOADING, false) == true ||
            !extras?.getString(DocumentsContract.EXTRA_ERROR).isNullOrBlank()
        ) {
            incomplete = true
        }
        val idIndex = it.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
        val nameIndex = it.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
        val mimeIndex = it.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
        if (idIndex < 0 || nameIndex < 0 || mimeIndex < 0) {
            incomplete = true
            return@scanFolderQuery
        }
        val sizeIndex = it.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
        val modifiedIndex = it.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
        while (!observer.isCancelled() && it.moveToNext()) {
            observer.onEntryProcessed()
            val id = it.getString(idIndex)
            val name = it.getString(nameIndex)
            val mime = it.getString(mimeIndex)
            if (id.isNullOrBlank() || name == null || mime == null) {
                incomplete = true
                continue
            }
            val size = if (sizeIndex >= 0) it.getLong(sizeIndex) else 0L
            val modifiedAt = if (modifiedIndex >= 0) it.getLong(modifiedIndex) else 0L
            onDocument(
                ScannedDocument(
                    id = id,
                    name = name,
                    mime = mime,
                    size = size.takeIf { value -> value > 0L },
                    modifiedAt = modifiedAt.takeIf { value -> value > 0L }
                )
            )
        }
    }
    if (observer.isCancelled()) return 0
    return if (queryFailures != 0 || incomplete) 1 else 0
}

internal fun scanFolderQuery(
    query: (CancellationSignal?) -> Cursor?,
    observer: FolderScanObserver = NoopFolderScanObserver,
    consume: (Cursor) -> Unit
): Int {
    if (observer.isCancelled()) return 0
    return try {
        val cursor = query(observer.cancellationSignal)
            ?: throw IllegalStateException("Folder query returned no cursor")
        cursor.use { if (!observer.isCancelled()) consume(it) }
        0
    } catch (_: Exception) {
        if (observer.isCancelled()) 0 else 1
    }
}

internal class FolderScanOperations(
    private val context: Context,
    private val storage: DocumentStorageOperations = DocumentStorageOperations(context)
) {
    private val resolver get() = context.contentResolver
    private val orchestrator = FileCacheMediaScanOrchestrator(
        resolveContentUri = storage::resolveContentUri,
        contentUriToFilePath = storage::contentUriToFilePath,
        scanDocumentTree = ::scanDocumentTree,
        scanFileSystemAsDocumentTree = ::scanFileSystemAsDocumentTree,
        scanFileSystem = ::scanFileSystem,
        scanMediaStore = ::scanMediaStore
    )

    fun scanFolder(
        folder: String,
        observer: FolderScanObserver = NoopFolderScanObserver,
        collectTracks: Boolean = true
    ): ScanFolderResult = orchestrator.scanFolder(folder, observer, collectTracks)

    private fun scanDocumentTree(
        rootUri: Uri,
        tracks: ScanTrackAccumulator,
        observer: FolderScanObserver
    ): Int {
        if (observer.isCancelled()) return 0
        val root = DocumentFile.fromTreeUri(context, rootUri)
            ?: DocumentFile.fromSingleUri(context, rootUri)
            ?: return 1
        // A single root query also lets cancellation reach providers that stall
        // before child enumeration begins.
        var rootName: String? = null
        val rootFailures = scanFolderQuery({ signal ->
            resolver.query(root.uri, arrayOf(
                DocumentsContract.Document.COLUMN_MIME_TYPE,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME
            ), null, null, null, signal)
        }, observer) { cursor ->
            val mimeIndex = cursor.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_MIME_TYPE)
            val nameIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            if (cursor.moveToFirst() &&
                cursor.getString(mimeIndex) == DocumentsContract.Document.MIME_TYPE_DIR
            ) {
                val name = if (nameIndex >= 0) cursor.getString(nameIndex) else null
                rootName = normalized(name).ifBlank { "Folder" }
            }
        }
        if (observer.isCancelled()) return 0
        if (rootFailures != 0) return rootFailures
        val title = rootName ?: return 1
        val pending = ArrayDeque<DocumentNode>()
        val visitedDirectories = HashSet<Pair<String?, String>>()
        runCatching { DocumentsContract.getDocumentId(root.uri) }.getOrNull()?.let { rootDocId ->
            visitedDirectories.add(root.uri.authority to rootDocId)
        }
        pending.add(DocumentNode(root.uri, "", "", title))
        var failures = 0
        while (pending.isNotEmpty() && !observer.isCancelled()) {
            val current = pending.removeFirst()
            val childFailures = scanDocumentChildren(
                query = { signal ->
                    val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
                        current.directory,
                        DocumentsContract.getDocumentId(current.directory)
                    )
                    resolver.query(
                        childrenUri,
                        arrayOf(
                            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                            DocumentsContract.Document.COLUMN_MIME_TYPE,
                            DocumentsContract.Document.COLUMN_SIZE,
                            DocumentsContract.Document.COLUMN_LAST_MODIFIED
                        ),
                        null, null, null, signal
                    )
                },
                observer = observer
            ) { child ->
                val rawName = child.name.trim()
                val name = normalized(child.name).ifBlank { "media_file" }
                val childUri = DocumentsContract.buildDocumentUriUsingTree(rootUri, child.id)
                if (child.mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                    if (!visitedDirectories.add(rootUri.authority to child.id)) {
                        failures++
                        return@scanDocumentChildren
                    }
                    val rawRelative = joinRelative(current.rawRelative, rawName.ifBlank { name })
                    val displayRelative = joinRelative(current.displayRelative, name)
                    pending.add(DocumentNode(childUri, rawRelative, displayRelative, name))
                    return@scanDocumentChildren
                }
                val media = MediaNameMetadata.mediaNameInfoOrNull(name, child.mime)
                    ?: return@scanDocumentChildren
                val groupKey = if (current.rawRelative.isBlank()) {
                    rootUri.toString()
                } else {
                    "${rootUri}::${current.rawRelative}"
                }
                remember(
                    tracks,
                    ScannedTrack(
                        path = childUri.toString(),
                        title = media.title,
                        groupKey = groupKey,
                        groupTitle = current.title,
                        groupSubtitle = if (current.displayRelative.isBlank()) {
                            title
                        } else {
                            "$title/${current.displayRelative}"
                        },
                        isVideo = media.isVideo,
                        fileSizeBytes = child.size,
                        modifiedAtMs = child.modifiedAt
                    ),
                    observer
                )
            }
            failures += childFailures
        }
        return failures
    }

    private fun scanFileSystem(
        root: File,
        tracks: ScanTrackAccumulator,
        observer: FolderScanObserver
    ): Int = scanFiles(root, null, tracks, observer)

    private fun scanFileSystemAsDocumentTree(
        rootUri: Uri,
        root: File,
        tracks: ScanTrackAccumulator,
        observer: FolderScanObserver
    ): Int = scanFiles(root, rootUri, tracks, observer)

    private fun scanFiles(
        root: File,
        documentRoot: Uri?,
        tracks: ScanTrackAccumulator,
        observer: FolderScanObserver
    ): Int {
        if (!root.exists() || !root.isDirectory) return 1
        val rootName = normalized(root.name).ifBlank { "Folder" }
        val pending = ArrayDeque<File>()
        val visitedDirectories = HashSet<String>()
        runCatching { root.canonicalPath }.getOrNull()?.let(visitedDirectories::add)
        pending.add(root)
        var failures = 0
        while (pending.isNotEmpty() && !observer.isCancelled()) {
            val directory = pending.removeFirst()
            val children = try {
                directory.listFiles()
            } catch (_: Exception) {
                null
            }
            if (children == null) {
                failures++
                continue
            }
            val relative = directory.relativeToOrNull(root)?.path
                ?.replace(File.separatorChar, '/')
                .orEmpty()
            for (child in children) {
                if (observer.isCancelled()) break
                observer.onEntryProcessed()
                if (child.isDirectory) {
                    val canonicalDir = runCatching { child.canonicalPath }.getOrNull()
                    if (canonicalDir == null || !visitedDirectories.add(canonicalDir)) {
                        failures++
                        continue
                    }
                    pending.add(child)
                    continue
                }
                if (!child.isFile) continue
                val media = MediaNameMetadata.mediaNameInfoOrNull(child.name) ?: continue
                val groupKey = if (documentRoot == null) {
                    directory.absolutePath
                } else if (relative.isBlank()) {
                    documentRoot.toString()
                } else {
                    "${documentRoot}::$relative"
                }
                remember(
                    tracks,
                    ScannedTrack(
                        path = child.absolutePath,
                        title = media.title,
                        groupKey = groupKey,
                        groupTitle = normalized(directory.name).ifBlank { rootName },
                        groupSubtitle = if (relative.isBlank()) rootName else "$rootName/$relative",
                        isVideo = media.isVideo,
                        fileSizeBytes = child.length().takeIf { it > 0L },
                        modifiedAtMs = child.lastModified().takeIf { it > 0L }
                    ),
                    observer
                )
            }
        }
        return failures
    }

    private fun scanMediaStore(
        folder: String,
        tracks: ScanTrackAccumulator,
        observer: FolderScanObserver
    ): Int {
        if (observer.isCancelled()) return 0
        val collection = MediaStore.Files.getContentUri("external")
        val projection = mutableListOf(
            MediaStore.Files.FileColumns._ID,
            MediaStore.Files.FileColumns.DISPLAY_NAME,
            MediaStore.Files.FileColumns.MIME_TYPE,
            MediaStore.Files.FileColumns.SIZE,
            MediaStore.Files.FileColumns.DATE_MODIFIED
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            projection.add(MediaStore.Files.FileColumns.RELATIVE_PATH)
        } else {
            @Suppress("DEPRECATION")
            projection.add(MediaStore.Files.FileColumns.DATA)
        }
        val folderQuery = mediaStoreFolderQuery(
            sdkInt = Build.VERSION.SDK_INT,
            folder = folder,
            primaryExternalStorageRoot = Environment.getExternalStorageDirectory().absolutePath
        )
        val mediaTypeSelection =
            "${MediaStore.Files.FileColumns.MEDIA_TYPE} IN (" +
                "${MediaStore.Files.FileColumns.MEDIA_TYPE_AUDIO}, " +
                "${MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO})"
        val selection = folderQuery.selection?.let { "($it) AND $mediaTypeSelection" }
            ?: mediaTypeSelection
        return scanFolderQuery(query = { signal ->
            resolver.query(
                collection,
                projection.toTypedArray(),
                selection,
                folderQuery.selectionArgs.takeIf { it.isNotEmpty() }?.toTypedArray(),
                null,
                signal
            )
        }, observer = observer) { cursor ->
            val idIndex = cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns._ID)
            val nameIndex = cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.DISPLAY_NAME)
            val mimeIndex = cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.MIME_TYPE)
            val sizeIndex = cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.SIZE)
            val modifiedIndex = cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.DATE_MODIFIED)
            val pathColumn = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                MediaStore.Files.FileColumns.RELATIVE_PATH
            } else {
                MediaStore.Files.FileColumns.DATA
            }
            val pathIndex = cursor.getColumnIndexOrThrow(pathColumn)
            while (!observer.isCancelled() && cursor.moveToNext()) {
                observer.onEntryProcessed()
                val name = normalized(cursor.getString(nameIndex))
                val mime = cursor.getString(mimeIndex)
                val media = MediaNameMetadata.mediaNameInfoOrNull(name, mime) ?: continue
                val storedPath = cursor.getString(pathIndex).orEmpty().replace('\\', '/')
                val directory = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    storedPath.trimEnd('/')
                } else {
                    File(storedPath).parent.orEmpty().replace('\\', '/')
                }
                if (!mediaStoreDirectoryMatches(directory, folderQuery.directoryFilter)) continue
                val path = ContentUris.withAppendedId(collection, cursor.getLong(idIndex)).toString()
                val groupTitle = directory.substringAfterLast('/').ifBlank { "Media" }
                remember(
                    tracks,
                    ScannedTrack(
                        path = path,
                        title = media.title,
                        groupKey = directory.ifBlank { folderQuery.directoryFilter },
                        groupTitle = groupTitle,
                        groupSubtitle = directory.ifBlank { groupTitle },
                        isVideo = media.isVideo,
                        fileSizeBytes = cursor.getLong(sizeIndex).takeIf { it > 0L },
                        modifiedAtMs = cursor.getLong(modifiedIndex).takeIf { it > 0L }?.times(1000L)
                    ),
                    observer
                )
            }
        }
    }

    private fun remember(
        tracks: ScanTrackAccumulator,
        track: ScannedTrack,
        observer: FolderScanObserver
    ) {
        tracks.remember(track, observer)
    }

    private fun normalized(value: String?): String =
        MediaNameMetadata.normalizeDisplayName(value.orEmpty())

    private fun joinRelative(parent: String, child: String): String = when {
        parent.isBlank() -> child
        child.isBlank() -> parent
        else -> "$parent/$child"
    }

    private data class DocumentNode(
        val directory: Uri,
        val rawRelative: String,
        val displayRelative: String,
        val title: String
    )
}
