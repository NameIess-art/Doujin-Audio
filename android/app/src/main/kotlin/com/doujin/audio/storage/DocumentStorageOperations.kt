package com.doujin.audio.storage

import android.content.Context
import android.net.Uri
import android.os.CancellationSignal
import android.provider.DocumentsContract
import android.webkit.MimeTypeMap
import androidx.documentfile.provider.DocumentFile
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.util.Locale

internal class DocumentStorageOperations(
    private val context: Context
) {
    private val contentResolver get() = context.contentResolver
    internal val contentResolverForPermissions get() = contentResolver
    private val filesDir get() = context.filesDir

    private val paths = DocumentPathResolver(context)
    private val jsonDocuments = JsonDocumentStorage(context, paths)
    private val workTexts = WorkTextDocumentReader(context, paths)

    fun readJsonDocument(locationKind: String, basePath: String, name: String) =
        jsonDocuments.readJsonDocument(locationKind, basePath, name)

    fun writeJsonDocument(locationKind: String, basePath: String, name: String,
        bytes: ByteArray, mode: String, expectedRevision: String?) =
        jsonDocuments.writeJsonDocument(locationKind, basePath, name, bytes, mode, expectedRevision)

    fun deleteJsonDocument(locationKind: String, basePath: String, name: String,
        expectedRevision: String) =
        jsonDocuments.deleteJsonDocument(locationKind, basePath, name, expectedRevision)

    fun discoverWorkTexts(folderPath: String) = workTexts.discoverWorkTexts(folderPath)
    fun readDocumentBytes(path: String) = workTexts.readDocumentBytes(path)
    fun stageWorkPdf(path: String, destination: String, cancellation: CancellationSignal) =
        workTexts.stageWorkPdf(path, destination, cancellation)

    internal fun resolveContentUri(rawFolder: String) = paths.resolveContentUri(rawFolder)
    internal fun contentUriToFilePath(contentUri: String) = paths.contentUriToFilePath(contentUri)
    internal fun resolveDocumentFileForFolderPath(folderPath: String) = paths.resolveDocumentFileForFolderPath(folderPath)
    internal fun documentUriForTreeRoot(rootUri: Uri) = paths.documentUriForTreeRoot(rootUri)
    internal fun resolveDocumentUri(source: String) = paths.resolveDocumentUri(source)
    internal fun resolveParentFolderForFile(source: String) = paths.resolveParentFolderForFile(source)?.uri
    internal fun treeUriBaseForDocumentUri(uri: Uri) = paths.treeUriBaseForDocumentUri(uri)
    internal fun resolveRelativeDocumentUri(rootUri: Uri, relativePath: String) = paths.resolveRelativeDocumentUri(rootUri, relativePath)

    fun cacheFromUri(uriString: String, name: String, index: Int): String {
        val uri = Uri.parse(uriString)
        val safeExt = sanitizeCacheExtension(name, "bin")
        val outDir = File(filesDir, "doujin_audio_imports")
        if (!outDir.exists()) {
            outDir.mkdirs()
        }
        val outFile = File.createTempFile("import_${index}_", ".$safeExt", outDir)
        copyImportedDocumentToFile(outFile) {
            contentResolver.openInputStream(uri)
                ?: throw IllegalStateException("cannot open input stream")
        }
        return outFile.absolutePath
    }

    fun listChildFolders(folder: String): List<String> {
        val folderTrimmed = folder.trim()
        val uri = resolveContentUri(folderTrimmed)

        if (uri != null) {
            paths.listChildFoldersViaDocumentsContract(uri)?.let { return it }
            throw IllegalStateException("Unable to obtain a complete document folder listing.")
        }

        val root = File(folderTrimmed)
        if (!root.exists() || !root.isDirectory) {
            throw IllegalStateException("Filesystem folder does not exist.")
        }
        return try {
            root.listFiles()
                ?.filter { it.isDirectory }
                ?.map { it.absolutePath }
                ?.sortedBy { it.lowercase(Locale.US) }
                ?: throw IllegalStateException("Unable to list filesystem folder.")
        } catch (error: Exception) {
            throw IllegalStateException("Unable to list filesystem folder.", error)
        }
    }

    fun renameDocumentTarget(targetPath: String, newName: String, preserveExtension: Boolean = false): HashMap<String, String> =
        PersistedUriPermissionOperations.withPermissionLock {
            renameDocumentTargetLocked(targetPath, newName, preserveExtension)
        }

    private fun renameDocumentTargetLocked(
        targetPath: String,
        requestedName: String,
        preserveExtension: Boolean
    ): HashMap<String, String> {
        val target = paths.resolveDocumentRenameTarget(targetPath)
            ?: throw IllegalArgumentException("Cannot resolve rename target.")
        val document = DocumentFile.fromSingleUri(context, target.uri)
            ?: throw IllegalStateException("Cannot read rename target.")
        val previousName = document.name
        val newName = if (preserveExtension && !document.isDirectory) {
            val originalName = previousName
                ?: throw IllegalStateException("Cannot read rename target display name.")
            preserveDocumentExtension(originalName, requestedName)
        } else requestedName
        if (newName == previousName) return hashMapOf("path" to targetPath)

        // For tree-root targets the SAF provider may refuse to rename the
        // directory because the app only holds a grant on that root itself,
        // not on its parent.  Fall back to java.io.File.renameTo which works
        // when the app has MANAGE_EXTERNAL_STORAGE or the path is on primary
        // external storage.
        if (target.treeRoot) {
            val fileRenamedPath = tryRenameTreeRootViaFile(target, newName)
            if (fileRenamedPath != null) {
                return hashMapOf("path" to fileRenamedPath)
            }
            // File rename not available 閳?fall through to SAF rename.
        }

        val renamedUri = DocumentsContract.renameDocument(contentResolver, target.uri, newName)
            ?: throw IllegalStateException("Provider did not return renamed document uri.")
        var renamedPermissionUri: Uri? = renamedUri
        val renamedPath = when {
            target.syntheticBase != null -> {
                renamedPermissionUri = null
                val parent = target.syntheticParentRelative.orEmpty()
                if (parent.isBlank()) {
                    "${target.syntheticBase}::$newName"
                } else {
                    "${target.syntheticBase}::$parent/$newName"
                }
            }
            target.treeRoot -> {
                val documentId = paths.documentIdForUri(renamedUri)
                    ?: throw IllegalStateException("Cannot resolve renamed tree document id.")
                val authority = renamedUri.authority ?: target.rootUri?.authority
                    ?: throw IllegalStateException("Cannot resolve renamed tree authority.")
                val renamedTreeUri = DocumentsContract.buildTreeDocumentUri(authority, documentId)
                renamedPermissionUri = renamedTreeUri
                renamedTreeUri.toString()
            }
            else -> renamedUri.toString()
        }
        val permissionSourceUri = if (shouldMigratePermissionAfterRename(
                hasTreeRootGrant = target.rootUri != null,
                renamingTreeRoot = target.treeRoot
            )
        ) {
            target.rootUri ?: target.uri
        } else {
            null
        }
        try {
            if (permissionSourceUri != null && renamedPermissionUri != null) {
                PersistedUriPermissionOperations.migrateRenamedGrant(
                    contentResolver,
                    permissionSourceUri,
                    renamedPermissionUri
                )
            }
        } catch (error: SecurityException) {
            if (!previousName.isNullOrBlank()) {
                runCatching {
                    DocumentsContract.renameDocument(
                        contentResolver,
                        renamedUri,
                        previousName
                    )
                }
            }
            throw error
        }
        val actualName = DocumentFile.fromSingleUri(context, renamedUri)?.name ?: newName
        return hashMapOf("path" to renamedPath, "name" to actualName)
    }

    /**
     * Attempts to rename a tree-root directory using [java.io.File].
     * This works when the app has MANAGE_EXTERNAL_STORAGE or the path is on
     * primary external storage and the document ID encodes the relative path
     * (e.g. "primary:Music/MyFolder").
     *
     * Returns the new content URI string on success, or null if the rename
     * could not be performed via this path.
     */
    private fun tryRenameTreeRootViaFile(
        target: DocumentRenameTarget,
        newName: String
    ): String? {
        if (newName.isBlank() ||
            newName == "." ||
            newName == ".." ||
            newName.contains('/') ||
            newName.contains('\\') ||
            newName.contains("..")
        ) {
            return null
        }
        val rootUri = target.rootUri ?: return null
        val authority = rootUri.authority ?: return null
        val documentId = paths.documentIdForUri(target.uri) ?: return null
        // Document IDs for primary external storage look like "primary:path/to/dir".
        val colonIndex = documentId.indexOf(':')
        if (colonIndex < 0) return null
        val volumeName = documentId.substring(0, colonIndex)
        val relativePath = documentId.substring(colonIndex + 1)
        val volumeRoot = paths.resolveVolumeRoot(volumeName) ?: return null
        val containedOldPath = resolveContainedFilePath(volumeRoot, relativePath) ?: return null
        val oldFile = java.io.File(containedOldPath)
        if (!oldFile.exists() || !oldFile.isDirectory) return null
        val parentFile = oldFile.parentFile ?: return null
        val containedNewPath = resolveContainedFilePath(parentFile.path, newName) ?: return null
        val newFile = java.io.File(containedNewPath)
        if (newFile.parentFile?.canonicalFile != parentFile.canonicalFile) return null
        if (newFile.exists() && newFile.canonicalFile != oldFile.canonicalFile) return null

        val canonicalRootPath = java.io.File(volumeRoot).canonicalPath
            .trimEnd(java.io.File.separatorChar)
        val rootPrefix = canonicalRootPath + java.io.File.separatorChar
        val canonicalParentPath = parentFile.canonicalPath.trimEnd(java.io.File.separatorChar)
        if (canonicalParentPath != canonicalRootPath && !canonicalParentPath.startsWith(rootPrefix)) {
            return null
        }
        if (!oldFile.renameTo(newFile)) return null

        // Build the new tree URI with the updated document ID.
        val canonicalNewPath = newFile.canonicalPath
        if (!canonicalNewPath.startsWith(rootPrefix)) {
            runCatching { newFile.renameTo(oldFile) }
            return null
        }
        val newRelativePath = canonicalNewPath
            .substring(rootPrefix.length)
            .replace(java.io.File.separatorChar, '/')
            .trimStart('/')
        val newDocumentId = "$volumeName:$newRelativePath"
        val newTreeUri = DocumentsContract.buildTreeDocumentUri(authority, newDocumentId)
        try {
            PersistedUriPermissionOperations.migrateRenamedGrant(
                contentResolver,
                rootUri,
                newTreeUri
            )
        } catch (_: SecurityException) {
            runCatching { newFile.renameTo(oldFile) }
            return null
        }
        return newTreeUri.toString()
    }

    fun writeFileBytesToFolder(
        folderPath: String,
        name: String,
        bytes: ByteArray,
        mimeType: String?
    ): String? {
        val folder = resolveDocumentFileForFolderPath(folderPath) ?: return null
        return writeFileBytesToDocumentFolder(folder.uri, name, bytes)
    }

    internal fun writeFileBytesToDocumentFolder(
        folderUri: Uri, name: String, bytes: ByteArray,
        authorizeExisting: ((String?) -> Boolean)? = null,
        isValidBackup: (String) -> Boolean = { true },
        isValidCommitted: (String) -> Boolean = { true }
    ): String? {
        val saved = replaceSafDocumentInFolder(
            folderUri, name,
            authorizeExisting = authorizeExisting,
            isValidBackup = { isValidBackup(it.uri.toString()) },
            isValidCommitted = { isValidCommitted(it.uri.toString()) }
        ) { temporary ->
            contentResolver.openOutputStream(temporary.uri, "w")?.use { output ->
                output.write(bytes)
                output.flush()
            } ?: return@replaceSafDocumentInFolder false
            true
        }
        return saved?.uri?.toString()
    }

    // Never resolve a newly created child through fromTreeUri: that returns the
    // grant root even for a nested document URI.
    fun createArchiveEntry(parent: String, root: Boolean, name: String, source: String?): Map<String, String> {
        require(name.isNotBlank() && name != "." && name != ".." && '/' !in name && '\\' !in name)
        val folder = if (root) {
            resolveDocumentUri(parent) ?: throw IOException("Missing import root")
        } else Uri.parse(parent)
        val mime = if (source == null) DocumentsContract.Document.MIME_TYPE_DIR else
            MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase(Locale.US))
                ?: "application/octet-stream"
        val prior = listReadableDirectoryDocuments(context, folder, requireComplete = true)
        if (prior.any { paths.sameDocumentName(it.name, name) }) throw IOException("Import name occupied")
        val uri = DocumentsContract.createDocument(contentResolver, folder, mime, name)
            ?: throw IOException("Cannot create archive entry")
        if (prior.any { it.uri == uri }) throw IOException("Provider reused existing document")
        try {
            val actual = DocumentFile.fromSingleUri(context, uri)?.name ?: throw IOException("Missing display name")
            if (!root && actual != name) throw IOException("Provider changed archive path")
            if (source != null) {
                File(source).inputStream().use { input ->
                    contentResolver.openOutputStream(uri, "w")?.use { output ->
                        input.copyTo(output, 64 * 1024)
                    } ?: throw IOException("Cannot write archive entry")
                }
            }
            return mapOf("uri" to uri.toString(), "name" to actual)
        } catch (error: Exception) {
            runCatching {
                if (source != null) DocumentsContract.deleteDocument(contentResolver, uri)
                else rollbackArchiveEntry(uri, null)
            }.onFailure(error::addSuppressed)
            throw error
        }
    }

    fun rollbackArchiveEntry(uri: Uri, crc: Long?): Boolean {
        val document = DocumentFile.fromSingleUri(context, uri) ?: return false
        if (crc == null) {
            if (!document.isDirectory || listReadableDirectoryDocuments(context, uri, requireComplete = true).isNotEmpty()) return false
        } else {
            if (!document.isFile) return false
            val checksum = java.util.zip.CRC32()
            contentResolver.openInputStream(uri)?.use { input ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    checksum.update(buffer, 0, count)
                }
            } ?: return false
            if (checksum.value != crc) return false
        }
        return DocumentsContract.deleteDocument(contentResolver, uri)
    }

    fun ensureFolderPath(
        folderPath: String,
        relativePath: String,
        overwrite: Boolean
    ): String? {
        val root = resolveDocumentFileForFolderPath(folderPath) ?: return null
        val actualSegments = mutableListOf<String>()
        val folder = ensureRelativeDocumentDirectory(root, relativePath, overwrite, actualSegments)
            ?: return null
        return if (folder.exists()) actualSegments.joinToString("/") else null
    }

    fun documentPathExists(targetPath: String): Boolean =
        documentPathExistence(targetPath) == true

    /**
     * Tri-state SAF existence probe:
     * - `true`: document exists and is accessible.
     * - `false`: confirmed absent (or non-content URI).
     * - `null`: indeterminate (revoked grant, SecurityException, or provider error).
     */
    fun documentPathExistence(targetPath: String): Boolean? {
        val trimmed = targetPath.trim()
        if (!trimmed.startsWith("content://")) return false
        if (trimmed.contains("::")) {
            val (baseUri, segments) = parseStrictSyntheticChildPathOrNull(trimmed) ?: return false
            return try {
                val rootExists = queryDocumentUriExistence(baseUri)
                if (rootExists != true) {
                    return null
                }
                val uri = when (
                    val lookup = paths.resolveRelativeDocumentUriTriState(
                        baseUri,
                        segments.joinToString("/"),
                        ignoreCase = true
                    )
                ) {
                    is DocumentPathResolver.DocumentPathLookupResult.Found -> lookup.uri
                    DocumentPathResolver.DocumentPathLookupResult.NotFound -> return false
                    DocumentPathResolver.DocumentPathLookupResult.Indeterminate -> return null
                }
                queryDocumentUriExistence(uri)
            } catch (_: SecurityException) {
                null
            } catch (_: java.io.FileNotFoundException) {
                false
            } catch (_: Exception) {
                null
            }
        }
        return queryDocumentUriExistence(Uri.parse(trimmed))
    }

    private fun queryDocumentUriExistence(uri: Uri): Boolean? {
        return try {
            val queryUri = if (DocumentsContract.isTreeUri(uri) && !DocumentsContract.isDocumentUri(context, uri)) {
                val treeDocId = DocumentsContract.getTreeDocumentId(uri)
                if (treeDocId.isNullOrBlank()) return null
                DocumentsContract.buildDocumentUriUsingTree(uri, treeDocId)
            } else {
                uri
            }
            val cursor = context.contentResolver.query(
                queryUri,
                arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID),
                null,
                null,
                null
            ) ?: return null
            cursor.use {
                if (it.extras?.getBoolean(DocumentsContract.EXTRA_LOADING, false) == true) {
                    return null
                }
                val idIdx = it.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                if (idIdx < 0) return null
                if (!it.moveToFirst()) return false
                val docId = if (it.isNull(idIdx)) null else it.getString(idIdx)
                if (docId.isNullOrBlank()) null else true
            }
        } catch (_: SecurityException) {
            null
        } catch (_: java.io.FileNotFoundException) {
            false
        } catch (_: Exception) {
            null
        }
    }

    fun copyFileToFolder(
        sourcePath: String,
        folderPath: String,
        relativePath: String,
        overwrite: Boolean
    ): Boolean {
        val source = java.io.File(sourcePath)
        if (!source.exists() || !source.isFile) return false

        val normalizedRelative = relativePath.trim().replace('\\', '/')
        if (normalizedRelative.isBlank()) return false

        val folder = resolveDocumentFileForFolderPath(folderPath) ?: return false
        val targetFolder = ensureRelativeDocumentDirectory(
            folder,
            normalizedRelative.substringBeforeLast('/', missingDelimiterValue = ""),
            overwrite
        ) ?: return false

        val targetName = normalizedRelative.substringAfterLast('/')
        val mimeType = MimeTypeMap.getSingleton()
            .getMimeTypeFromExtension(targetName.substringAfterLast('.', "").lowercase(Locale.US))
            ?: "application/octet-stream"
        if (!overwrite) {
            return writeSafDocumentIfAbsent(
                folder = targetFolder,
                targetName = targetName,
                mimeType = mimeType
            ) { targetUri ->
                java.io.FileInputStream(source).use { input ->
                    contentResolver.openOutputStream(targetUri, "w")?.use { output ->
                        input.copyTo(output, 64 * 1024)
                        output.flush()
                    } ?: return@writeSafDocumentIfAbsent false
                }
                true
            }
        }

        return replaceSafDocumentInFolder(targetFolder.uri, targetName) { temporary ->
            java.io.FileInputStream(source).use { input ->
                contentResolver.openOutputStream(temporary.uri, "w")?.use { output ->
                    input.copyTo(output, 64 * 1024)
                    output.flush()
                } ?: return@replaceSafDocumentInFolder false
            }
            true
        } != null
    }

    private fun replaceSafDocumentInFolder(
        folder: Uri,
        targetName: String,
        isValidCommitted: (DocumentFile) -> Boolean = { true },
        authorizeExisting: ((String?) -> Boolean)? = null,
        isValidBackup: (DocumentFile) -> Boolean = { true },
        writeTemp: (DocumentFile) -> Boolean
    ): DocumentFile? {
        val documents = listReadableDirectoryDocuments(context, folder)
        fun findFile(name: String, ignoreCase: Boolean = false, entries: List<DirectoryDocument> = documents): DocumentFile? {
            val document = entries.firstOrNull {
                it.mime.isNotEmpty() && it.mime != DocumentsContract.Document.MIME_TYPE_DIR &&
                    paths.normalizeDisplayName(it.name.trim()).equals(name, ignoreCase = ignoreCase)
            } ?: return null
            return DocumentFile.fromSingleUri(context, document.uri)
        }
        val existing = findFile(targetName) ?: findFile(targetName, ignoreCase = true)
        val staleBackup = findFile("$targetName.doujin.bak")
        val tempName = "$targetName.doujin.part"
        val staleTemp = findFile(tempName)
        if (staleTemp != null && !runCatching { staleTemp.delete() }.getOrDefault(false)) {
            return null
        }

        return replaceSafDocument(
            targetName = targetName,
            existing = existing,
            staleBackup = staleBackup,
            createTemp = {
                // ExternalStorageProvider appends an extension when MIME type does not
                // match the .part suffix; octet-stream preserves the exact staging filename.
                DocumentsContract.createDocument(
                    contentResolver,
                    folder,
                    "application/octet-stream",
                    tempName
                )?.let { DocumentFile.fromSingleUri(context, it) }
            },
            writeTemp = writeTemp,
            isValidCommitted = isValidCommitted,
            authorizeCommit = authorizeExisting?.let { authorize ->
                {
                    val entries = listReadableDirectoryDocuments(context, folder)
                    val current = findFile(targetName, entries = entries)
                        ?: findFile(targetName, ignoreCase = true, entries = entries)
                    authorize(current?.uri?.toString()) && current?.uri == existing?.uri
                }
            },
            isValidBackup = isValidBackup,
            rename = { document, name -> paths.renameDocumentFile(document, name) },
            delete = { document -> document.delete() }
        )
    }

    fun copyFileToUri(sourcePath: String, targetUri: String): Boolean {
        val source = File(sourcePath)
        if (!source.exists() || !source.isFile) {
            throw IllegalArgumentException("source file does not exist")
        }
        val uri = Uri.parse(targetUri)
        java.io.FileInputStream(source).use { input ->
            val outputStream = try {
                contentResolver.openOutputStream(uri, "wt")
            } catch (_: IllegalArgumentException) {
                contentResolver.openOutputStream(uri, "w")
            } catch (_: UnsupportedOperationException) {
                contentResolver.openOutputStream(uri, "w")
            } ?: throw IllegalStateException("cannot open export destination")
            outputStream.use { output ->
                input.copyTo(output, 64 * 1024)
                output.flush()
            }
        }
        return true
    }

    fun deleteDocumentPath(targetPath: String): Boolean {
        val trimmed = targetPath.trim()
        if (!trimmed.startsWith("content://")) return false
        if (trimmed.contains("::")) {
            val (baseUri, segments) = parseStrictSyntheticChildPath(trimmed)
            val uri = paths.resolveStrictChildDocumentUri(baseUri, segments)
                ?: return false
            return DocumentFile.fromSingleUri(context, uri)?.delete() == true
        }
        val uri = Uri.parse(trimmed)
        val document = DocumentFile.fromSingleUri(context, uri)
        if (document?.exists() == true) return document.delete()
        return DocumentFile.fromTreeUri(context, uri)?.delete() == true
    }

    private fun ensureRelativeDocumentDirectory(
        root: DocumentFile,
        relativeDirectory: String,
        overwrite: Boolean,
        actualSegments: MutableList<String>? = null
    ): DocumentFile? {
        if (relativeDirectory.isBlank()) return root
        var currentUri = root.uri
        for (segment in relativeDirectory.split('/')) {
            if (segment.isBlank()) continue
            val entries = runCatching {
                listReadableDirectoryDocuments(context, currentUri)
            }.getOrNull() ?: return null
            val next = entries.firstOrNull { paths.sameDocumentName(it.name, segment) }
            val (nextUri, actualName) = when {
                next == null -> {
                    val createdUri = runCatching {
                        DocumentsContract.createDocument(
                            contentResolver,
                            currentUri,
                            DocumentsContract.Document.MIME_TYPE_DIR,
                            segment
                        )
                    }.getOrNull() ?: return null
                    val resolvedName = if (actualSegments != null) {
                        DocumentFile.fromSingleUri(context, createdUri)?.name
                    } else {
                        null
                    }
                    createdUri to resolvedName
                }
                next.mime == DocumentsContract.Document.MIME_TYPE_DIR -> next.uri to next.name
                segment.substringAfterLast('.', "")
                    .equals("json", ignoreCase = true) -> return null
                overwrite -> {
                    if (!runCatching {
                            DocumentsContract.deleteDocument(contentResolver, next.uri)
                        }.getOrDefault(false)
                    ) {
                        return null
                    }
                    val createdUri = runCatching {
                        DocumentsContract.createDocument(
                            contentResolver,
                            currentUri,
                            DocumentsContract.Document.MIME_TYPE_DIR,
                            segment
                        )
                    }.getOrNull() ?: return null
                    val resolvedName = if (actualSegments != null) {
                        DocumentFile.fromSingleUri(context, createdUri)?.name
                    } else {
                        null
                    }
                    createdUri to resolvedName
                }
                else -> return null
            }
            // Providers may shorten or otherwise change a requested display name.
            if (actualSegments != null) {
                actualSegments.add(actualName?.takeIf { it.isNotBlank() } ?: return null)
            }
            currentUri = nextUri
        }
        return DocumentFile.fromTreeUri(context, currentUri)?.takeIf { it.uri == currentUri }
            ?: DocumentFile.fromSingleUri(context, currentUri)
    }

    private fun writeSafDocumentIfAbsent(
        folder: DocumentFile,
        targetName: String,
        mimeType: String,
        write: (Uri) -> Boolean
    ): Boolean {
        return createSafDocumentIfAbsent(
            listFiles = { listReadableDirectoryDocuments(context, folder.uri) },
            isTarget = {
                it.mime.isNotEmpty() &&
                    it.mime != DocumentsContract.Document.MIME_TYPE_DIR &&
                    paths.sameDocumentName(it.name, targetName)
            },
            sameDocument = { first, second -> first.uri == second.uri },
            create = {
                DocumentsContract.createDocument(contentResolver, folder.uri, mimeType, targetName)
                    ?.let { uri -> DirectoryDocument(uri, targetName, mimeType) }
            },
            write = { write(it.uri) },
            delete = { DocumentsContract.deleteDocument(contentResolver, it.uri) }
        )
    }
}

internal fun sanitizeCacheExtension(name: String, fallback: String): String {
    val leaf = name
        .replace('\\', '/')
        .substringAfterLast('/')
        .trim()
    val dotIndex = leaf.lastIndexOf('.')
    if (dotIndex <= 0 || dotIndex >= leaf.length - 1) return fallback
    val sanitized = leaf.substring(dotIndex + 1)
        .filter { it.isLetterOrDigit() || it == '_' || it == '-' }
        .take(16)
    return sanitized.ifBlank { fallback }
}

internal fun preserveDocumentExtension(displayName: String, requestedStem: String): String {
    val dot = displayName.lastIndexOf('.')
    val extension = if (dot > 0) displayName.substring(dot) else ""
    return requestedStem + extension
}

internal fun copyImportedDocumentToFile(outFile: File, openInput: () -> InputStream) {
    try {
        openInput().use { input ->
            FileOutputStream(outFile).use { output ->
                input.copyTo(output, 64 * 1024)
                output.flush()
            }
        }
    } catch (error: Throwable) {
        try {
            if (outFile.exists() && !outFile.delete()) {
                error.addSuppressed(IOException("Cannot remove failed import: ${outFile.absolutePath}"))
            }
        } catch (cleanupError: Exception) {
            error.addSuppressed(cleanupError)
        }
        throw error
    }
}
