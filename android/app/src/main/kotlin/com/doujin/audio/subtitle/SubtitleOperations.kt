package com.doujin.audio.subtitle

import com.doujin.audio.metadata.MediaNameMetadata
import com.doujin.audio.storage.*
import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import java.io.File
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.Locale

private val subtitleExtensions = setOf("vtt", "webvtt", "lrc", "srt", "ass", "ssa", "txt")

internal fun isSupportedSubtitleFileName(name: String): Boolean =
    name.substringAfterLast('.', "").lowercase(Locale.US) in subtitleExtensions
private val translatedSubtitlePattern = Regex("\\.translated\\.[a-z-]+(?:\\.\\d+)?\\.srt$", RegexOption.IGNORE_CASE)
private val mediaExtensions = setOf(
    "mp3", "aac", "m4a", "ogg", "oga", "opus", "wav", "flac",
    "mp4", "mkv", "webm", "mov", "m4v", "avi", "3gp"
)

internal class SubtitleExistsException : IOException("A subtitle already exists for this track.")
internal class SubtitleSourceChangedException : IOException("The subtitle source has changed.")

private fun subtitleStem(name: String): String {
    var current = MediaNameMetadata.normalizeDisplayName(name).lowercase(Locale.US)
    while (current.contains('.')) {
        val extension = current.substringAfterLast('.')
        if (extension !in subtitleExtensions && extension !in mediaExtensions) break
        current = current.substringBeforeLast('.')
    }
    return current
}

internal fun subtitleMatchRank(audioName: String, subtitleName: String): Int {
    if (subtitleName.substringAfterLast('.', "").lowercase(Locale.US) !in subtitleExtensions) return 10
    if (isTranslatedSubtitle(subtitleName)) return 10
    val audioStem = subtitleStem(audioName)
    val subtitleStem = subtitleStem(subtitleName)
    return when {
        subtitleStem == audioStem -> 0
        subtitleStem.startsWith("$audioStem.") -> 1
        subtitleStem.startsWith("${audioStem}_") -> 2
        subtitleStem.startsWith("$audioStem ") -> 3
        else -> 10
    }
}

internal fun isTranslatedSubtitle(name: String): Boolean =
    translatedSubtitlePattern.containsMatchIn(name)

internal fun isTrackSubtitle(audioName: String, subtitleName: String): Boolean =
    if (isTranslatedSubtitle(subtitleName)) {
        subtitleName.startsWith("$audioName.translated.", ignoreCase = true) &&
            subtitleName.substringAfterLast('.', "").lowercase(Locale.US) in subtitleExtensions
    } else subtitleMatchRank(audioName, subtitleName) < 10

internal fun translatedSubtitleName(audioName: String, suffix: String, extension: String, version: Int = 1): String {
    subtitleDestinationName(audioName, extension)
    require(Regex("\\.translated\\.[A-Za-z-]+").matches(suffix)) { "Invalid translated subtitle suffix" }
    require(version > 0) { "Invalid subtitle version" }
    return audioName + suffix + (if (version == 1) "" else ".$version") + extension.lowercase(Locale.US)
}

internal fun listLocalTrackSubtitles(trackPath: String): List<HashMap<String, String>> {
    val track = File(trackPath)
    if (!track.isFile) throw IOException("Audio file does not exist: $trackPath")
    return track.parentFile?.listFiles()?.filter { it.isFile && isTrackSubtitle(track.name, it.name) }
        ?.sortedWith(compareBy<File> { subtitleMatchRank(track.name, it.name) }.thenBy { it.name.lowercase(Locale.US) })
        ?.map { hashMapOf("sourcePath" to it.absolutePath, "name" to it.name) }
        ?: throw IOException("Cannot read audio directory")
}

internal fun saveNewLocalTrackSubtitle(trackPath: String, extension: String, bytes: ByteArray, suffix: String): String {
    val track = File(trackPath)
    if (!track.isFile) throw IOException("Audio file does not exist: $trackPath")
    synchronized(SubtitleOperations::class.java) {
        var version = 1
        while (true) {
            val name = translatedSubtitleName(track.name, suffix, extension, version++)
            val siblings = track.parentFile?.listFiles() ?: throw IOException("Cannot read audio directory")
            if (siblings.any { it.name.equals(name, ignoreCase = true) }) continue
            val target = File(track.parentFile, name)
            if (!target.createNewFile()) continue
            try {
                target.writeBytes(bytes)
                return target.absolutePath
            } catch (error: Exception) {
                if (!target.delete()) error.addSuppressed(IOException("Cannot remove incomplete subtitle"))
                throw error
            }
        }
    }
}

internal fun <T> createNewSubtitleDocument(
    targetName: String, listFiles: () -> Iterable<T>, name: (T) -> String,
    sameDocument: (T, T) -> Boolean, create: () -> T?, write: (T) -> Boolean,
    delete: (T) -> Boolean
): T? {
    val before = listFiles()
    if (before.any { name(it).equals(targetName, ignoreCase = true) }) return null
    val created = create() ?: throw IOException("Cannot create subtitle")
    // A provider may return an existing URI from createDocument. Do not write or delete it.
    if (before.any { sameDocument(it, created) }) throw IOException("Provider returned an existing subtitle")
    try {
        if (name(created) != targetName || listFiles().any {
            name(it).equals(targetName, ignoreCase = true) && !sameDocument(it, created)
        }) throw IOException("Provider changed or duplicated the subtitle name")
        if (!write(created)) throw IOException("Cannot write subtitle")
        return created
    } catch (error: Exception) {
        if (!delete(created)) error.addSuppressed(IOException("Cannot remove incomplete subtitle"))
        throw error
    }
}

internal fun subtitleDestinationName(audioName: String, extension: String): String {
    require(extension.startsWith('.') && extension.drop(1).lowercase(Locale.US) in subtitleExtensions) {
        "Unsupported subtitle extension: $extension"
    }
    return audioName.substringBeforeLast('.', audioName) + extension.lowercase(Locale.US)
}

internal fun <T> trackDocumentFolder(
    groupKey: String?, resolveGroup: (String) -> T?, inferParent: () -> T,
    containsTrack: (T) -> Boolean
): T {
    // Scanning records the parent separately: document IDs are opaque and need not encode it.
    val parent = if (!groupKey.isNullOrBlank() && groupKey.startsWith("content://")) {
        resolveGroup(groupKey) ?: throw IOException("Cannot resolve audio parent directory")
    } else inferParent()
    if (!containsTrack(parent)) throw IOException("Cannot locate audio parent directory")
    return parent
}

internal fun saveLocalTrackSubtitle(
    trackPath: String, extension: String, bytes: ByteArray, sourcePath: String?, overwrite: Boolean,
    deleteSource: (String) -> Boolean = { File(it).delete() },
    sameSource: (String, String) -> Boolean = { first, second ->
        !first.startsWith("content://") && !second.startsWith("content://") &&
            File(first).canonicalFile == File(second).canonicalFile
    }
): String {
    if (sourcePath != null) {
        require(!sameSource(sourcePath, trackPath)) {
            "Subtitle source cannot be the audio track"
        }
        if (!sourcePath.startsWith("content://")) {
            val sourceFile = File(sourcePath)
            require(!sourceFile.isDirectory && isSupportedSubtitleFileName(sourceFile.name)) {
                "Subtitle source must be a subtitle file"
            }
        }
    }
    val track = File(trackPath)
    if (!track.isFile) throw IOException("Audio file does not exist: $trackPath")
    val siblings = track.parentFile?.listFiles()?.filter { it.isFile }
        ?: throw IOException("Cannot read audio directory")
    val matching = siblings.filter { subtitleMatchRank(track.name, it.name) < 10 }
        .sortedWith(compareBy<File> { subtitleMatchRank(track.name, it.name) }.thenBy { it.name.lowercase(Locale.US) })
    val name = subtitleDestinationName(track.name, extension)
    val target = siblings.firstOrNull { it.name.equals(name, ignoreCase = true) } ?: File(track.parentFile, name)
    if (sourcePath != null && sameSource(sourcePath, target.absolutePath)) {
        return target.absolutePath
    }
    if (sourcePath != null && matching.isNotEmpty() && !overwrite) throw SubtitleExistsException()
    val saved = replaceSafDocument(
        targetName = target.name, existing = target.takeIf { it.exists() }, staleBackup = null,
        createTemp = { File.createTempFile("subtitle_", ".part", track.parentFile) },
        writeTemp = { it.writeBytes(bytes); true },
        isValidCommitted = { sourcePath == null || deleteSource(sourcePath) },
        rename = { file, newName -> File(file.parentFile, newName).takeIf { file.renameTo(it) } },
        delete = { it.delete() }
    ) ?: throw IOException("Cannot save subtitle")
    // Prefix matches can belong to another track in the same directory.
    for (old in matching) {
        if (subtitleMatchRank(track.name, old.name) != 0) continue
        if (old.canonicalFile == saved.canonicalFile || (sourcePath != null && sameSource(old.absolutePath, sourcePath))) continue
        if (!old.delete()) throw IOException("Cannot remove replaced subtitle: ${old.name}")
    }
    return saved.absolutePath
}

internal class SubtitleOperations(private val context: Context, private val storage: DocumentStorageOperations) {
    private data class DocumentTrackDirectory(
        val folder: Uri,
        val entries: Iterable<DirectoryDocument>,
        val audioName: String
    )

    fun list(trackPath: String, groupKey: String?): List<HashMap<String, String>> {
        if (!trackPath.startsWith("content://")) return listLocalTrackSubtitles(trackPath)
        val (_, entries, audioName) = documentTrackFolder(trackPath, groupKey)
        return entries
            .filter { it.mime != DocumentsContract.Document.MIME_TYPE_DIR && isTrackSubtitle(audioName, it.name) }
            .sortedWith(compareBy<DirectoryDocument> { subtitleMatchRank(audioName, it.name) }.thenBy { it.name.lowercase(Locale.US) })
            .map { hashMapOf("sourcePath" to it.uri.toString(), "name" to it.name) }
    }
    fun resolve(trackPath: String, groupKey: String?): HashMap<String, String>? {
        if (!trackPath.startsWith("content://")) return resolveFile(trackPath)
        return try { resolveDocument(trackPath, groupKey) } catch (_: Exception) { null }
            ?: storage.contentUriToFilePath(trackPath)?.let(::resolveFile)
    }

    fun check(tracks: List<Pair<String, String>>): List<String> {
        val directories = mutableMapOf<Uri, Map<String, DirectoryDocument>>()
        val subtitlesByDirectory = mutableMapOf<Uri, Map<String, DirectoryDocument>>()
        val localSubtitlesByDirectory = mutableMapOf<String, Map<String, File>>()
        return tracks.mapNotNull { (trackPath, groupKey) ->
            var safResolved = false
            val hasDocument = if (trackPath.startsWith("content://")) {
                try {
                    val (folder, entries, audioName) = documentTrackFolder(trackPath, groupKey, directories)
                    safResolved = true
                    subtitlesByDirectory.getOrPut(folder) {
                        indexSubtitleDocuments(entries)
                    }[subtitleStem(audioName)] != null
                } catch (_: Exception) {
                    false
                }
            } else {
                false
            }
            if (hasDocument) return@mapNotNull trackPath
            if (safResolved) return@mapNotNull null
            val filePath = if (trackPath.startsWith("content://")) {
                storage.contentUriToFilePath(trackPath)
            } else {
                trackPath
            } ?: return@mapNotNull null
            val trackFile = File(filePath)
            val parent = trackFile.parentFile ?: return@mapNotNull null
            val subtitleMap = localSubtitlesByDirectory.getOrPut(parent.absolutePath) {
                indexLocalSubtitleFiles(parent)
            }
            val matched = subtitleMap[subtitleStem(trackFile.name)]
            trackPath.takeIf { matched != null && matched.isFile && matched.canRead() }
        }
    }

    private fun indexLocalSubtitleFiles(parent: File): Map<String, File> {
        val files = parent.listFiles() ?: return emptyMap()
        val best = mutableMapOf<String, Pair<Int, File>>()
        fun include(stem: String, rank: Int, file: File) {
            val previous = best[stem]
            if (previous == null || rank < previous.first ||
                (rank == previous.first &&
                    file.name.lowercase(Locale.US) < previous.second.name.lowercase(Locale.US))
            ) {
                best[stem] = rank to file
            }
        }
        for (file in files) {
            if (!file.isFile) continue
            val name = file.name
            if (name.substringAfterLast('.', "").lowercase(Locale.US) !in subtitleExtensions ||
                isTranslatedSubtitle(name)
            ) continue
            val stem = subtitleStem(name)
            include(stem, 0, file)
            stem.forEachIndexed { index, character ->
                val rank = when (character) {
                    '.' -> 1
                    '_' -> 2
                    ' ' -> 3
                    else -> return@forEachIndexed
                }
                include(stem.substring(0, index), rank, file)
            }
        }
        return best.mapValues { it.value.second }
    }

    private fun indexSubtitleDocuments(entries: Iterable<DirectoryDocument>): Map<String, DirectoryDocument> {
        val best = mutableMapOf<String, Pair<Int, DirectoryDocument>>()
        fun include(stem: String, rank: Int, entry: DirectoryDocument) {
            val previous = best[stem]
            if (previous == null || rank < previous.first ||
                (rank == previous.first &&
                    entry.name.lowercase(Locale.US) < previous.second.name.lowercase(Locale.US))
            ) {
                best[stem] = rank to entry
            }
        }
        for (entry in entries) {
            if (entry.mime == DocumentsContract.Document.MIME_TYPE_DIR ||
                entry.name.substringAfterLast('.', "").lowercase(Locale.US) !in subtitleExtensions ||
                isTranslatedSubtitle(entry.name)
            ) continue
            val stem = subtitleStem(entry.name)
            include(stem, 0, entry)
            stem.forEachIndexed { index, character ->
                val rank = when (character) {
                    '.' -> 1
                    '_' -> 2
                    ' ' -> 3
                    else -> return@forEachIndexed
                }
                include(stem.substring(0, index), rank, entry)
            }
        }
        return best.mapValues { it.value.second }
    }

    private fun documentTrackFolder(
        trackPath: String,
        groupKey: String?,
        directories: MutableMap<Uri, Map<String, DirectoryDocument>>? = null
    ): DocumentTrackDirectory {
        val trackUri = storage.resolveDocumentUri(trackPath) ?: throw IOException("Cannot resolve audio document")
        val trackId = DocumentsContract.getDocumentId(trackUri)
        var entries: Iterable<DirectoryDocument> = emptyList()
        var trackEntry: DirectoryDocument? = null
        val parent = trackDocumentFolder(groupKey, storage::resolveDocumentUri, {
            val rootUri = Uri.parse(trackPath.substringBefore("/document/", trackPath))
            val parentId = trackId.substringBeforeLast('/', DocumentsContract.getTreeDocumentId(rootUri))
            DocumentsContract.buildDocumentUriUsingTree(rootUri, parentId)
        }, { folder ->
            if (folder.authority != trackUri.authority) return@trackDocumentFolder false
            val indexed = directories?.getOrPut(folder) {
                listReadableDirectoryDocuments(context, folder)
                    .associateBy { DocumentsContract.getDocumentId(it.uri) }
            }
            val listed = indexed?.values ?: listReadableDirectoryDocuments(context, folder)
            val matched = if (indexed == null) {
                listed.firstOrNull { DocumentsContract.getDocumentId(it.uri) == trackId }
            } else indexed[trackId]
            if (matched != null) {
                entries = listed
                trackEntry = matched
                true
            } else {
                false
            }
        })
        val name = trackEntry?.name?.takeIf { it.isNotEmpty() } ?: run {
            val projection = arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            context.contentResolver.query(trackUri, projection, null, null, null)?.use {
                if (!it.moveToFirst()) null else it.getString(it.getColumnIndexOrThrow(projection[0]))
            } ?: throw IOException("Cannot read audio document name")
        }
        return DocumentTrackDirectory(parent, entries, name)
    }

    private fun matches(entries: Iterable<DirectoryDocument>, audioName: String): List<DirectoryDocument> =
        entries
            .filter { it.mime != DocumentsContract.Document.MIME_TYPE_DIR && subtitleMatchRank(audioName, it.name) < 10 }
            .sortedWith(compareBy<DirectoryDocument> { subtitleMatchRank(audioName, it.name) }.thenBy { it.name.lowercase(Locale.US) })

    private fun resolveDocument(trackPath: String, groupKey: String?): HashMap<String, String>? {
        val (_, entries, audioName) = documentTrackFolder(trackPath, groupKey)
        val best = matches(entries, audioName).firstOrNull() ?: return null
        val text = context.contentResolver.openInputStream(best.uri)
            ?.bufferedReader(StandardCharsets.UTF_8)?.use { it.readText() } ?: return null
        return result(best.uri.toString(), best.name, text)
    }

    private fun findFile(trackPath: String): File? {
        val track = File(trackPath)
        return track.parentFile?.listFiles()?.filter { it.isFile && subtitleMatchRank(track.name, it.name) < 10 }
            ?.minWithOrNull(compareBy<File> { subtitleMatchRank(track.name, it.name) }.thenBy { it.name.lowercase(Locale.US) })
    }

    private fun resolveFile(trackPath: String): HashMap<String, String>? {
        val best = findFile(trackPath) ?: return null
        val text = try { best.readText(StandardCharsets.UTF_8) } catch (_: Exception) { return null }
        return result(best.absolutePath, best.name, text)
    }

    @Synchronized
    fun writeEdited(
        trackPath: String, groupKey: String?, sourcePath: String, bytes: ByteArray,
        expectedRevision: String
    ): String {
        fun findSource(entries: Iterable<DirectoryDocument>) = entries.firstOrNull {
            it.mime != DocumentsContract.Document.MIME_TYPE_DIR && sameDocument(it.uri.toString(), sourcePath)
        }
        val trackFolder = if (trackPath.startsWith("content://")) {
            runCatching { documentTrackFolder(trackPath, groupKey) }.getOrNull()
        } else null
        val sibling = trackFolder?.let { findSource(it.entries) }
        val folder = if (sibling != null) checkNotNull(trackFolder).folder else
            storage.resolveParentFolderForFile(sourcePath)
                ?: throw IOException("Cannot locate a directory for safe subtitle replacement")
        val source = sibling ?: findSource(listReadableDirectoryDocuments(context, folder))
            ?: throw SubtitleSourceChangedException()
        val original = storage.readDocumentBytes(sourcePath) ?: throw SubtitleSourceChangedException()
        if (subtitleDocumentRevision(original) != expectedRevision) throw SubtitleSourceChangedException()

        var conflict = false
        fun stillOriginal(path: String?): Boolean =
            (path != null && storage.readDocumentBytes(path)?.contentEquals(original) == true)
                .also { if (!it) conflict = true }

        val saved = storage.writeFileBytesToDocumentFolder(
            folder, source.name, bytes,
            authorizeExisting = { current ->
                if (current == null || !sameDocument(current, sourcePath)) {
                    conflict = true
                    false
                } else stillOriginal(current)
            },
            isValidBackup = ::stillOriginal,
            isValidCommitted = { storage.readDocumentBytes(it)?.contentEquals(bytes) == true }
        )
        if (conflict) throw SubtitleSourceChangedException()
        return saved ?: throw IOException("Cannot replace subtitle safely")
    }

    @Synchronized
    fun writeTranscription(
        trackPath: String, groupKey: String?, bytes: ByteArray,
        primaryPath: String?, primaryRevision: String?
    ): String {
        val (folder, entries, audioName) = documentTrackFolder(trackPath, groupKey)
        fun isSamePrimary(candidate: String?): Boolean = when {
            candidate == null || primaryPath == null -> candidate == primaryPath
            else -> sameDocument(candidate, primaryPath)
        }
        fun hasExpectedContents(candidate: String): Boolean =
            storage.readDocumentBytes(candidate)?.let(::subtitleDocumentRevision) == primaryRevision
        fun primaryMatches(files: Iterable<DirectoryDocument>): Boolean {
            val current = matches(files, audioName).firstOrNull()?.uri?.toString()
            return isSamePrimary(current) && (current == null || hasExpectedContents(current))
        }
        if (!primaryMatches(entries)) throw SubtitleExistsException()
        val preferred = subtitleDestinationName(audioName, ".srt")
        val usedNames = entries.filterNot { isSamePrimary(it.uri.toString()) }
            .map { it.name.lowercase(Locale.US) }.toSet()
        val stem = preferred.removeSuffix(".srt")
        val destination = generateSequence(0) { it + 1 }.map { version ->
            when (version) {
                0 -> preferred
                1 -> "$stem.asr.srt"
                else -> "$stem.asr.$version.srt"
            }
        }.first { it.lowercase(Locale.US) !in usedNames }
        val primaryAtDestination = entries.any {
            it.name.equals(destination, ignoreCase = true) && isSamePrimary(it.uri.toString())
        }
        var conflict = false
        val saved = storage.writeFileBytesToDocumentFolder(
            folder, destination, bytes,
            authorizeExisting = { current ->
                val existingIsAllowed = if (primaryAtDestination) {
                    current != null && isSamePrimary(current)
                } else current == null
                val authorized = existingIsAllowed &&
                    primaryMatches(listReadableDirectoryDocuments(context, folder))
                if (!authorized) conflict = true
                authorized
            },
            isValidBackup = { backup ->
                hasExpectedContents(backup).also { if (!it) conflict = true }
            },
            isValidCommitted = {
                if (primaryPath == null || primaryAtDestination) {
                    true
                } else if (!hasExpectedContents(primaryPath)) {
                    conflict = true
                    false
                } else {
                    storage.deleteDocumentPath(primaryPath)
                }
            }
        )
        if (conflict) throw SubtitleExistsException()
        return saved ?: throw IOException("Cannot save subtitle")
    }

    @Synchronized
    fun write(trackPath: String, groupKey: String?, extension: String, bytes: ByteArray, sourcePath: String?, overwrite: Boolean,
        createNew: Boolean = false, fileNameSuffix: String? = null): String {
        if (createNew) {
            require(sourcePath == null && !overwrite) { "Independent subtitles cannot replace or move a source" }
            val suffix = requireNotNull(fileNameSuffix) { "Missing subtitle filename suffix" }
            translatedSubtitleName("track.mp3", suffix, extension)
            if (!trackPath.startsWith("content://")) return saveNewLocalTrackSubtitle(trackPath, extension, bytes, suffix)
            val (folder, initialEntries, audioName) = documentTrackFolder(trackPath, groupKey)
            var version = 1
            var cachedBefore: Iterable<DirectoryDocument>? = initialEntries
            while (true) {
                val name = translatedSubtitleName(audioName, suffix, extension, version++)
                if (cachedBefore != null && cachedBefore.any { it.name.equals(name, ignoreCase = true) }) {
                    continue
                }
                val saved = createNewSubtitleDocument(
                    targetName = name,
                    listFiles = {
                        val cached = cachedBefore
                        if (cached != null) {
                            cachedBefore = null
                            cached
                        } else {
                            listReadableDirectoryDocuments(context, folder)
                        }
                    },
                    name = { it.name }, sameDocument = { first, second -> sameDocument(first.uri.toString(), second.uri.toString()) },
                    create = {
                        DocumentsContract.createDocument(context.contentResolver, folder, "application/octet-stream", name)?.let { uri ->
                            val projection = arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                            val actualName = runCatching {
                                context.contentResolver.query(uri, projection, null, null, null)?.use {
                                    if (it.moveToFirst()) it.getString(it.getColumnIndexOrThrow(projection[0])) else null
                                }
                            }.getOrNull()
                            DirectoryDocument(uri, actualName.orEmpty(), "application/octet-stream")
                        }
                    },
                    write = { document ->
                        context.contentResolver.openOutputStream(document.uri, "w")?.use { it.write(bytes); it.flush(); true } ?: false
                    }, delete = { storage.deleteDocumentPath(it.uri.toString()) }
                )
                if (saved != null) return saved.uri.toString()
            }
        }
        if (sourcePath != null) {
            validateMoveSource(trackPath, sourcePath)
        }
        if (!trackPath.startsWith("content://")) {
            return saveLocalTrackSubtitle(trackPath, extension, bytes, sourcePath, overwrite, ::deleteSource, ::sameDocument)
        }
        val (folder, entries, audioName) = documentTrackFolder(trackPath, groupKey)
        val matching = matches(entries, audioName)
        val name = subtitleDestinationName(audioName, extension)
        val existing = matching.firstOrNull { it.name.equals(name, ignoreCase = true) }
        if (sourcePath != null && existing != null && sameDocument(sourcePath, existing.uri.toString())) {
            return existing.uri.toString()
        }
        if (sourcePath != null && matching.isNotEmpty() && !overwrite) throw SubtitleExistsException()
        val saved = storage.writeFileBytesToDocumentFolder(folder, existing?.name ?: name, bytes) {
            sourcePath == null || sameDocument(sourcePath, it) || deleteSource(sourcePath)
        }
            ?: throw IOException("Cannot save subtitle")
        for (old in matching) {
            if (subtitleMatchRank(audioName, old.name) != 0) continue
            val oldPath = old.uri.toString()
            if (sameDocument(oldPath, saved) || old == existing || (sourcePath != null && sameDocument(oldPath, sourcePath))) continue
            if (!storage.deleteDocumentPath(oldPath)) throw IOException("Cannot remove replaced subtitle")
        }
        return saved
    }

    private fun validateMoveSource(trackPath: String, sourcePath: String) {
        require(!sameDocument(sourcePath, trackPath)) {
            "Subtitle source cannot be the audio track"
        }
        if (!sourcePath.startsWith("content://")) {
            val sourceFile = File(sourcePath)
            require(!sourceFile.isDirectory && isSupportedSubtitleFileName(sourceFile.name)) {
                "Subtitle source must be a subtitle file"
            }
            return
        }
        val sourceUri = Uri.parse(sourcePath)
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE
        )
        val cursor = try {
            context.contentResolver.query(sourceUri, projection, null, null, null)
        } catch (error: Exception) {
            throw IllegalArgumentException("Subtitle source metadata cannot be verified", error)
        } ?: throw IllegalArgumentException("Subtitle source metadata is unavailable")
        cursor.use {
            if (!it.moveToFirst()) {
                throw IllegalArgumentException("Subtitle source document does not exist")
            }
            val nameIndex = it.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            val mimeIndex = it.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
            if (nameIndex < 0 || mimeIndex < 0) {
                throw IllegalArgumentException("Subtitle source metadata columns are missing")
            }
            val displayName = it.getString(nameIndex)?.trim().orEmpty()
            val mime = it.getString(mimeIndex)?.trim().orEmpty()
            if (displayName.isEmpty() || mime.isEmpty()) {
                throw IllegalArgumentException("Subtitle source metadata is incomplete")
            }
            if (mime == DocumentsContract.Document.MIME_TYPE_DIR ||
                mime.startsWith("audio/", ignoreCase = true) ||
                mime.startsWith("video/", ignoreCase = true) ||
                !isSupportedSubtitleFileName(displayName)
            ) {
                throw IllegalArgumentException("Subtitle source must be a subtitle document")
            }
        }
    }

    private fun deleteSource(path: String): Boolean =
        if (path.startsWith("content://")) storage.deleteDocumentPath(path) else File(path).delete()

    private fun sameDocument(first: String, second: String): Boolean {
        if (first == second) return true
        if (!first.startsWith("content://") || !second.startsWith("content://")) {
            val firstPath = if (first.startsWith("content://")) storage.contentUriToFilePath(first) ?: return false else first
            val secondPath = if (second.startsWith("content://")) storage.contentUriToFilePath(second) ?: return false else second
            return File(firstPath).canonicalFile == File(secondPath).canonicalFile
        }
        val firstUri = Uri.parse(first)
        val secondUri = Uri.parse(second)
        if (!DocumentsContract.isDocumentUri(context, firstUri) || !DocumentsContract.isDocumentUri(context, secondUri)) return false
        return firstUri.authority == secondUri.authority &&
            DocumentsContract.getDocumentId(firstUri) == DocumentsContract.getDocumentId(secondUri)
    }

    private fun result(source: String, name: String, text: String): HashMap<String, String> =
        hashMapOf("sourcePath" to source, "extension" to name.substringAfterLast('.').lowercase(Locale.US), "text" to text)
}

private fun subtitleDocumentRevision(bytes: ByteArray): String =
    MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
