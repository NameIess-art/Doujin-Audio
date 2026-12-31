package com.doujin.audio.channel

import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.os.OperationCanceledException
import com.doujin.audio.scanner.*
import com.doujin.audio.storage.*
import com.doujin.audio.subtitle.subtitleDestinationName
import com.doujin.audio.subtitle.translatedSubtitleName
import com.doujin.audio.subtitle.SubtitleExistsException
import com.doujin.audio.subtitle.SubtitleSourceChangedException

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

internal sealed interface FileCacheTaskResult<out T> {
    data class Success<T>(val value: T) : FileCacheTaskResult<T>
    data class Failure(val exception: Exception) : FileCacheTaskResult<Nothing>
}

internal fun fileCacheTaskFailure(throwable: Throwable): FileCacheTaskResult.Failure =
    FileCacheTaskResult.Failure(
        throwable as? Exception ?: RuntimeException(
            throwable.message ?: throwable.javaClass.simpleName,
            throwable
        )
    )

internal fun trackSubtitleWriteAction(
    arguments: ChannelArgumentReader,
    writeEdited: (String, String?, String, ByteArray, String) -> String,
    writeTrack: (String, String?, String, ByteArray, String?, Boolean, Boolean, String?) -> String,
    writeTranscription: ((String, String?, ByteArray, String?, String?) -> String)? = null
): () -> Any {
    val bytes = arguments.requiredByteArray("bytes")
    val trackPath = arguments.requiredString("trackPath")
    val groupKey = arguments.optionalString("groupKey")
    if (arguments.optionalString("path") != null) {
        val path = arguments.requiredString("path")
        val revision = arguments.requiredString("expectedRevision")
        require(path.startsWith("content://") && revision.matches(Regex("[0-9a-f]{64}"))) {
            "Editing an SAF subtitle requires the original document and its revision"
        }
        return { writeEdited(trackPath, groupKey, path, bytes, revision) }
    }
    val extension = arguments.requiredString("extension")
    subtitleDestinationName("track.mp3", extension)
    val sourcePath = arguments.optionalString("sourcePath")?.let {
        arguments.requiredString("sourcePath")
    }
    if (sourcePath != null) {
        require(sourcePath.trim() != trackPath.trim()) {
            "Subtitle source cannot be the audio track"
        }
    }
    val overwrite = arguments.optionalBoolean("overwrite", false)
    val createNew = arguments.optionalBoolean("createNew", false)
    val suffix = arguments.optionalString("fileNameSuffix")
    if (arguments.optionalBoolean("replacePrimary", false)) {
        require(trackPath.startsWith("content://") && extension == ".srt" &&
            sourcePath == null && !overwrite && !createNew && suffix == null) {
            "Transcription requires a primary subtitle revision for an SAF track"
        }
        val primaryPath = arguments.optionalString("primaryPath")
        val revision = arguments.optionalString("primaryRevision")
        require(if (primaryPath == null) revision == null else
            primaryPath.startsWith("content://") && revision?.matches(Regex("[0-9a-f]{64}")) == true) {
            "Invalid primary subtitle revision"
        }
        val writer = requireNotNull(writeTranscription)
        return { writer(trackPath, groupKey, bytes, primaryPath, revision) }
    }
    if (createNew) {
        require(sourcePath == null && !overwrite) { "Independent subtitles cannot replace or move a source" }
        translatedSubtitleName("track.mp3", arguments.requiredString("fileNameSuffix"), extension)
    }
    return { writeTrack(trackPath, groupKey, extension, bytes, sourcePath, overwrite, createNew, suffix) }
}

internal class FileCacheTaskExecutor {
    private val closed = AtomicBoolean(false)
    private val threadIndex = AtomicInteger()
    private val executor = Executors.newFixedThreadPool(2) { runnable ->
        Thread(
            runnable,
            "doujin-file-task-${threadIndex.incrementAndGet()}"
        ).apply { isDaemon = true }
    }
    // Decoder work and artwork providers can block both interactive workers.
    private val metadataExecutor = Executors.newFixedThreadPool(2) { runnable ->
        Thread(runnable, "doujin-file-metadata-${threadIndex.incrementAndGet()}").apply { isDaemon = true }
    }
    // Slow duration backfills must not occupy the workers serving visible artwork and documents.
    private val durationBackfillExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "doujin-duration-backfill").apply { isDaemon = true }
    }
    // SAF copies can wait on a slow SD card or remote document provider for
    // minutes. Keep their queue separate from subtitle and artwork requests.
    private val transferExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "doujin-file-transfer").apply { isDaemon = true }
    }

    fun <T> submit(
        block: () -> T,
        completion: (FileCacheTaskResult<T>) -> Unit
    ): Boolean = submit(executor, block, completion)

    fun <T> submitTransfer(
        block: () -> T,
        completion: (FileCacheTaskResult<T>) -> Unit
    ): Boolean = submit(transferExecutor, block, completion)

    fun <T> submitMetadata(
        block: () -> T,
        completion: (FileCacheTaskResult<T>) -> Unit
    ): Boolean = submit(metadataExecutor, block, completion)

    fun <T> submitDurationBackfill(
        block: () -> T,
        completion: (FileCacheTaskResult<T>) -> Unit
    ): Boolean = submit(durationBackfillExecutor, block, completion)

    private fun <T> submit(
        target: ExecutorService,
        block: () -> T,
        completion: (FileCacheTaskResult<T>) -> Unit
    ): Boolean {
        if (closed.get()) return false
        return try {
            target.execute {
                val taskResult = try {
                    FileCacheTaskResult.Success(block())
                } catch (throwable: Throwable) {
                    fileCacheTaskFailure(throwable)
                }
                completion(taskResult)
            }
            true
        } catch (_: RejectedExecutionException) {
            false
        }
    }

    fun shutdownNow() {
        if (closed.compareAndSet(false, true)) {
            executor.shutdownNow()
            metadataExecutor.shutdownNow()
            durationBackfillExecutor.shutdownNow()
            transferExecutor.shutdownNow()
        }
    }
}

internal class FileCacheMethodHandler(
    private val operations: FileCacheOperations,
    private val scanStreamHandler: FileCacheScanStreamHandler,
    private val taskExecutor: FileCacheTaskExecutor,
    private val launchExportFile: (
        String,
        String,
        String,
        MethodChannel.Result
    ) -> Unit,
    private val launchPickAudioFiles: (MethodChannel.Result) -> Unit,
    private val launchPickAudioFolder: (MethodChannel.Result) -> Unit
) : MethodChannel.MethodCallHandler {
    private val closed = AtomicBoolean(false)
    private val workPdfCopies = ConcurrentHashMap<String, CancellationSignal>()
    private val mainHandler by lazy { Handler(Looper.getMainLooper()) }

    private fun runOnMainThread(
        result: MethodChannel.Result,
        method: String,
        action: () -> Unit
    ) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            action()
            return
        }
        mainHandler.post { withChannelErrors(result, method, action) }
    }

    private inline fun withChannelErrors(result: MethodChannel.Result, method: String, action: () -> Unit) {
        try {
            action()
        } catch (exception: IllegalArgumentException) {
            result.error(
                ChannelErrorCodes.INVALID_ARGUMENT,
                exception.message ?: "Invalid channel arguments",
                mapOf("method" to method)
            )
        } catch (exception: Exception) {
            result.error(
                ChannelErrorCodes.PLATFORM_ERROR,
                exception.message ?: "File operation failed",
                mapOf("method" to method)
            )
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val envelopeResult = ChannelEnvelopeResult(result)
        withChannelErrors(envelopeResult, call.method) {
            handleMethodCall(call, call.argumentReader(), envelopeResult)
        }
    }

    private fun handleMethodCall(
        call: MethodCall,
        arguments: ChannelArgumentReader,
        result: MethodChannel.Result
    ) {
        when (call.method) {
            FileCacheMethods.CACHE_FROM_URI -> {
                val uriString = arguments.requiredString("uri")
                val name = arguments.requiredString("name")
                val index = arguments.requiredInt("index")
                runAsync(
                    result = result,
                    queue = Queue.TRANSFER,
                    errorCode = { e ->
                        if (e is IllegalStateException) "open_failed" else "cache_failed"
                    }
                ) {
                    operations.documentStorage.cacheFromUri(uriString, name, index)
                }
            }
            FileCacheMethods.GET_STORAGE_USAGE -> runAsync(
                result,
                errorCode = { "storage_usage_failed" }
            ) {
                operations.storageUsage()
            }
            FileCacheMethods.SCAN_FOLDER -> {
                val folder = arguments.requiredString("folder")
                runAsync(
                    result = result,
                    queue = Queue.SCAN,
                    errorCode = { e ->
                        when (e) {
                            is SecurityException -> "scan_permission_denied"
                            is IllegalStateException -> "scan_provider_error"
                            else -> "scan_unknown_error"
                        }
                    }
                ) {
                    val tracks = operations.folderScan.scanFolder(folder).tracks
                    val payload = ArrayList<HashMap<String, Any?>>(tracks.size)
                    for (track in tracks) {
                        payload.add(track.toScanPayload())
                    }
                    payload
                }
            }
            FileCacheMethods.START_FOLDER_SCAN -> {
                val taskId = arguments.requiredString("taskId")
                val generationId = arguments.requiredString("generationId")
                val folder = arguments.requiredString("folder")
                val chunkSize = arguments.requiredInt("chunkSize")
                require(chunkSize > 0) { "chunkSize must be positive" }
                result.success(
                    scanStreamHandler.startFolderScan(taskId, generationId, folder, chunkSize)
                )
            }
            FileCacheMethods.CANCEL_FOLDER_SCAN -> {
                val taskId = arguments.requiredString("taskId")
                scanStreamHandler.cancelFolderScan(taskId)
                result.success(true)
            }
            FileCacheMethods.ACKNOWLEDGE_FOLDER_SCAN_CHUNK -> {
                val taskId = arguments.requiredString("taskId")
                val chunkSequence = arguments.requiredLong("chunkSequence")
                require(chunkSequence > 0) { "chunkSequence must be positive" }
                result.success(scanStreamHandler.acknowledgeFolderScanChunk(taskId, chunkSequence))
            }
            FileCacheMethods.LIST_CHILD_FOLDERS -> {
                val folder = arguments.requiredString("folder")
                runAsync(result, errorCode = { "list_child_folders_failed" }) {
                    operations.documentStorage.listChildFolders(folder)
                }
            }
            FileCacheMethods.RENAME_DOCUMENT -> {
                val targetPath = arguments.requiredString("path")
                val name = arguments.requiredString("name")
                val preserveExtension = arguments.optionalBoolean("preserveExtension", false)
                runAsync(
                    result = result,
                    errorCode = { e ->
                        if (e is SecurityException) "rename_permission_denied" else "rename_failed"
                    }
                ) {
                    operations.documentStorage.renameDocumentTarget(targetPath, name, preserveExtension)
                }
            }
            FileCacheMethods.READ_JSON_DOCUMENT -> {
                val locationKind = arguments.requiredString("locationKind")
                validateJsonDocumentLocationKind(locationKind)
                val basePath = arguments.requiredString("basePath")
                val name = arguments.requiredString("name")
                runAsync(result, errorCode = { "json_document_read_failed" }) {
                    operations.documentStorage.readJsonDocument(locationKind, basePath, name)
                }
            }
            FileCacheMethods.RECONCILE_PERSISTED_URI_PERMISSIONS -> {
                val retainedUris = arguments.requiredList("retainedUris")
                    .mapIndexed { index, value ->
                        (value as? String)?.trim()?.takeIf(String::isNotEmpty)
                            ?: throw IllegalArgumentException(
                                "Invalid retainedUris item at index $index"
                            )
                    }
                    .toSet()
                runAsync(result, errorCode = { "uri_permission_reconcile_failed" }) {
                    operations.reconcilePersistedUriPermissions(retainedUris)
                }
            }
            FileCacheMethods.WRITE_JSON_DOCUMENT -> {
                val locationKind = arguments.requiredString("locationKind")
                validateJsonDocumentLocationKind(locationKind)
                val basePath = arguments.requiredString("basePath")
                val name = arguments.requiredString("name")
                val bytes = arguments.requiredByteArray("bytes")
                val mode = arguments.requiredString("mode")
                val expectedRevision = arguments.optionalString("expectedRevision")
                validateJsonDocumentWriteMode(mode, expectedRevision)
                runAsync(result, errorCode = { "json_document_write_failed" }) {
                    operations.documentStorage.writeJsonDocument(
                        locationKind,
                        basePath,
                        name,
                        bytes,
                        mode,
                        expectedRevision
                    )
                }
            }
            FileCacheMethods.DELETE_JSON_DOCUMENT -> {
                val locationKind = arguments.requiredString("locationKind")
                validateJsonDocumentLocationKind(locationKind)
                val basePath = arguments.requiredString("basePath")
                val name = arguments.requiredString("name")
                val expectedRevision = arguments.requiredString("expectedRevision")
                runAsync(result, errorCode = { "json_document_delete_failed" }) {
                    operations.documentStorage.deleteJsonDocument(
                        locationKind,
                        basePath,
                        name,
                        expectedRevision
                    )
                }
            }
            FileCacheMethods.WRITE_FILE_BYTES_TO_FOLDER -> {
                val folder = arguments.requiredString("folder")
                val name = arguments.requiredString("name")
                val bytes = arguments.requiredByteArray("bytes")
                val mimeType = arguments.optionalString("mimeType")
                runAsync(result, errorCode = { "folder_file_write_failed" }, queue = Queue.TRANSFER) {
                    operations.writeFileBytesToFolder(folder, name, bytes, mimeType)
                }
            }
            FileCacheMethods.DOCUMENT_PATH_EXISTS -> {
                val targetPath = arguments.requiredString("path")
                runAsync(result, errorCode = { "document_path_exists_failed" }) {
                    operations.documentStorage.documentPathExistence(targetPath)
                }
            }
            FileCacheMethods.RESOLVE_DOCUMENT_FILE_SYSTEM_PATH -> {
                val targetPath = arguments.requiredString("path")
                runAsync(result, errorCode = { "document_path_resolve_failed" }) {
                    operations.documentStorage.contentUriToFilePath(targetPath)
                }
            }
            FileCacheMethods.CREATE_ARCHIVE_ENTRY -> {
                val parent = arguments.requiredString("parent")
                val root = arguments.requiredBoolean("root")
                val name = arguments.requiredString("name")
                val directory = arguments.requiredBoolean("directory")
                val source = if (directory) null else arguments.requiredString("source")
                runAsync(result, errorCode = { "archive_create_failed" }, queue = Queue.TRANSFER) {
                    operations.documentStorage.createArchiveEntry(parent, root, name, source)
                }
            }
            FileCacheMethods.ROLLBACK_ARCHIVE_ENTRY -> {
                val uri = arguments.requiredString("uri")
                val directory = arguments.requiredBoolean("directory")
                val crc = if (directory) null else arguments.requiredLong("crc")
                runAsync(result, errorCode = { "archive_rollback_failed" }, queue = Queue.TRANSFER) {
                    operations.documentStorage.rollbackArchiveEntry(android.net.Uri.parse(uri), crc)
                }
            }
            FileCacheMethods.ENSURE_FOLDER_PATH -> {
                val folder = arguments.requiredString("folder")
                val relativePath = arguments.requiredString("relativePath", allowBlank = true)
                val overwrite = arguments.requiredBoolean("overwrite")
                runAsync(result, errorCode = { "ensure_folder_failed" }) {
                    operations.documentStorage.ensureFolderPath(folder, relativePath, overwrite)
                }
            }
            FileCacheMethods.EXPORT_FILE -> {
                val sourcePath = arguments.requiredString("sourcePath")
                val fileName = arguments.requiredString("fileName")
                val mimeType = arguments.requiredString("mimeType")
                runOnMainThread(result, call.method) {
                    launchExportFile(sourcePath, fileName, mimeType, result)
                }
            }
            FileCacheMethods.COPY_FILE_TO_FOLDER -> {
                val sourcePath = arguments.requiredString("sourcePath")
                val folder = arguments.requiredString("folder")
                val relativePath = arguments.requiredString("relativePath")
                val overwrite = arguments.requiredBoolean("overwrite")
                runAsync(result, errorCode = { "copy_file_failed" }, queue = Queue.TRANSFER) {
                    operations.documentStorage.copyFileToFolder(sourcePath, folder, relativePath, overwrite)
                }
            }
            FileCacheMethods.DELETE_DOCUMENT_PATH -> {
                val targetPath = arguments.requiredString("path")
                if (targetPath.trim().contains("::")) {
                    com.doujin.audio.storage.parseStrictSyntheticChildPath(targetPath)
                }
                runAsync(result, errorCode = {
                    if (it is IllegalArgumentException) ChannelErrorCodes.INVALID_ARGUMENT
                    else "delete_document_failed"
                }) {
                    operations.documentStorage.deleteDocumentPath(targetPath)
                }
            }
            FileCacheMethods.RESOLVE_TRACK_COVER -> {
                val trackPath = arguments.requiredString("path")
                val groupKey = arguments.optionalString("groupKey")
                val rootFolder = arguments.optionalString("rootFolder")
                runAsync(result, errorCode = { "cover_resolve_failed" }, queue = Queue.METADATA) {
                    operations.covers.resolve(trackPath, groupKey, rootFolder)
                }
            }
            FileCacheMethods.RESOLVE_VIDEO_FRAME -> {
                val trackPath = arguments.requiredString("path")
                val modifiedAtMs = arguments.optionalLong("modifiedAtMs")
                runAsync(result, errorCode = { "video_frame_resolve_failed" }, queue = Queue.METADATA) {
                    operations.mediaMetadata.resolveVideoFrame(trackPath, modifiedAtMs)
                }
            }
            FileCacheMethods.CACHE_WORK_IMAGE -> {
                val folder = arguments.requiredString("folder")
                val source = arguments.requiredString("path")
                require(folder.startsWith("content://") && source.startsWith("content://"))
                runAsync(result, errorCode = { "work_image_failed" }, queue = Queue.METADATA) {
                    operations.covers.cacheWorkImage(folder, source)
                }
            }
            FileCacheMethods.CREATE_IMAGE_THUMBNAIL -> {
                val source = arguments.requiredString("path")
                val destination = arguments.requiredString("destination")
                val maxEdge = arguments.requiredInt("maxEdge")
                val quality = arguments.requiredInt("quality")
                require(maxEdge in 1..4096 && quality in 1..100) { "Invalid thumbnail size or quality" }
                runAsync(result, errorCode = { "thumbnail_failed" }, queue = Queue.METADATA) {
                    operations.createImageThumbnail(source, destination, maxEdge, quality)
                }
            }
            FileCacheMethods.DISCOVER_WORK_SOURCE_PATHS -> {
                val folder = arguments.requiredString("folder")
                runAsync(result, errorCode = { "work_paths_failed" }, queue = Queue.METADATA) {
                    operations.discoverWorkSourcePaths(folder)
                }
            }
            FileCacheMethods.RESOLVE_MEDIA_DURATION -> {
                val trackPath = arguments.requiredString("path")
                val background = arguments.optionalBoolean("background", false)
                runAsync(result, errorCode = { "media_duration_resolve_failed" },
                    queue = if (background) Queue.DURATION_BACKFILL else Queue.METADATA) {
                    operations.mediaMetadata.resolveDurationMs(trackPath)
                }
            }
            FileCacheMethods.RESOLVE_MEDIA_DURATIONS -> {
                val paths = arguments.requiredStringList("paths")
                val background = arguments.optionalBoolean("background", false)
                runAsync(result, errorCode = { "media_duration_resolve_failed" },
                    queue = if (background) Queue.DURATION_BACKFILL else Queue.METADATA) {
                    val resolved = HashMap<String, Long>(paths.size)
                    for (trackPath in paths) {
                        val durationMs = operations.mediaMetadata.resolveDurationMs(trackPath)
                        if (durationMs != null && durationMs > 0L) {
                            resolved[trackPath] = durationMs
                        }
                    }
                    resolved
                }
            }
            FileCacheMethods.DISCOVER_ROOT_IMAGES -> {
                val trackPath = arguments.requiredString("path")
                val groupKey = arguments.optionalString("groupKey")
                val rootFolder = arguments.optionalString("rootFolder")
                val recursive = arguments.optionalBoolean("recursive", true)
                val preferredOnly = arguments.optionalBoolean("preferredOnly", false)
                runAsync(result, errorCode = { "cover_discover_failed" }, queue = Queue.METADATA) {
                    operations.covers.discover(trackPath, groupKey, rootFolder, recursive, preferredOnly)
                }
            }
            FileCacheMethods.RESOLVE_TRACK_SUBTITLE -> {
                val trackPath = arguments.requiredString("path")
                val groupKey = arguments.optionalString("groupKey")
                runAsync(result, errorCode = { "subtitle_resolve_failed" }) {
                    operations.subtitles.resolve(trackPath, groupKey)
                }
            }
            FileCacheMethods.LIST_TRACK_SUBTITLES -> {
                val trackPath = arguments.requiredString("trackPath")
                val groupKey = arguments.optionalString("groupKey")
                runAsync(result, errorCode = { "subtitle_list_failed" }) {
                    operations.subtitles.list(trackPath, groupKey)
                }
            }
            FileCacheMethods.CHECK_TRACK_SUBTITLES -> {
                val paths = arguments.requiredStringList("paths")
                val groupKeys = arguments.requiredStringList("groupKeys", allowBlank = true)
                require(paths.size == groupKeys.size) { "paths and groupKeys must have the same length" }
                runAsync(result, errorCode = { "subtitle_resolve_failed" }) {
                    operations.subtitles.check(paths.zip(groupKeys))
                }
            }
            FileCacheMethods.WRITE_TRACK_SUBTITLE -> {
                val write = trackSubtitleWriteAction(
                    arguments, operations.subtitles::writeEdited, operations.subtitles::write,
                    operations.subtitles::writeTranscription
                )
                runAsync(result, errorCode = {
                    when (it) {
                        is IllegalArgumentException -> ChannelErrorCodes.INVALID_ARGUMENT
                        is SubtitleExistsException -> "subtitle_exists"
                        is SubtitleSourceChangedException -> "subtitle_source_changed"
                        else -> "subtitle_write_failed"
                    }
                }, block = write)
            }
            FileCacheMethods.PICK_AUDIO_FILES -> runOnMainThread(result, call.method) {
                launchPickAudioFiles(result)
            }
            FileCacheMethods.PICK_AUDIO_FOLDER -> runOnMainThread(result, call.method) {
                launchPickAudioFolder(result)
            }
            FileCacheMethods.DISCOVER_WORK_TEXTS -> {
                val folder = arguments.requiredString("folder")
                runAsync(result, errorCode = { "discover_texts_failed" }, queue = Queue.METADATA) {
                    operations.documentStorage.discoverWorkTexts(folder)
                }
            }
            FileCacheMethods.OPEN_LAN_DOCUMENT -> {
                val path = arguments.requiredString("path")
                runAsync(result, errorCode = { "open_document_failed" }) {
                    operations.lanDocuments.open(path)
                }
            }
            FileCacheMethods.READ_LAN_DOCUMENT -> {
                val id = arguments.requiredLong("id")
                val skip = arguments.requiredLong("skip")
                val count = arguments.requiredIntInRange("count", 1..262144)
                require(skip >= 0)
                runAsync(result, errorCode = { "read_document_failed" }) {
                    operations.lanDocuments.read(id, skip, count)
                }
            }
            FileCacheMethods.CLOSE_LAN_DOCUMENT -> {
                val id = arguments.requiredLong("id")
                runAsync(result, errorCode = { "close_document_failed" }) {
                    operations.lanDocuments.close(id)
                    true
                }
            }
            FileCacheMethods.READ_DOCUMENT_BYTES -> {
                val path = arguments.requiredString("path")
                runAsync(result, errorCode = { if (it is DocumentTooLargeException) "document_too_large" else "read_document_failed" }) {
                    operations.documentStorage.readDocumentBytes(path)
                }
            }
            FileCacheMethods.STAGE_WORK_PDF -> {
                val path = arguments.requiredString("path")
                val destination = arguments.requiredString("destination")
                stageWorkPdf(path, destination, result)
            }
            FileCacheMethods.CANCEL_WORK_PDF -> {
                workPdfCopies[arguments.requiredString("destination")]?.cancel()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun stageWorkPdf(path: String, destination: String, result: MethodChannel.Result) {
        val cancellation = CancellationSignal()
        require(workPdfCopies.putIfAbsent(destination, cancellation) == null) {
            "PDF staging destination already in use"
        }
        val accepted = !closed.get() && taskExecutor.submitTransfer(
            block = { operations.documentStorage.stageWorkPdf(path, destination, cancellation) },
            completion = { taskResult ->
                workPdfCopies.remove(destination, cancellation)
                deliver(result, { exception ->
                    when (exception) {
                        is DocumentTooLargeException -> "document_too_large"
                        is OperationCanceledException -> "document_read_cancelled"
                        else -> "read_document_failed"
                    }
                }, taskResult)
            }
        )
        if (!accepted) {
            workPdfCopies.remove(destination, cancellation)
            result.error(ChannelErrorCodes.SERVICE_UNAVAILABLE, "File operations are unavailable", null)
        }
    }

    private enum class Queue { INTERACTIVE, TRANSFER, METADATA, DURATION_BACKFILL, SCAN }

    private fun runAsync(
        result: MethodChannel.Result,
        errorCode: (Exception) -> String = { "operation_failed" },
        queue: Queue = Queue.INTERACTIVE,
        block: () -> Any?
    ) {
        if (closed.get()) {
            result.error("operation_failed", "file operations are unavailable", null)
            return
        }
        val completion: (FileCacheTaskResult<Any?>) -> Unit = { taskResult ->
            deliver(result, errorCode, taskResult)
        }
        val accepted = when (queue) {
            Queue.TRANSFER -> taskExecutor.submitTransfer(block, completion)
            Queue.DURATION_BACKFILL -> taskExecutor.submitDurationBackfill(block, completion)
            Queue.METADATA -> taskExecutor.submitMetadata(block, completion)
            Queue.SCAN -> scanStreamHandler.submitLegacyTask(block, completion)
            Queue.INTERACTIVE -> taskExecutor.submit(block, completion)
        }
        if (!accepted) {
            result.error("operation_failed", "file operations are unavailable", null)
        }
    }

    private fun deliver(
        result: MethodChannel.Result,
        errorCode: (Exception) -> String,
        taskResult: FileCacheTaskResult<Any?>
    ) {
        // Result accepts replies from any thread and encodes them synchronously.
        if (closed.get()) {
            result.error(ChannelErrorCodes.SERVICE_UNAVAILABLE, "File operations are unavailable", null)
            return
        }
        when (taskResult) {
            is FileCacheTaskResult.Success -> result.success(taskResult.value)
            is FileCacheTaskResult.Failure -> {
                val exception = taskResult.exception
                result.error(errorCode(exception), exception.message ?: "unknown error", null)
            }
        }
    }

    fun shutdown() {
        closed.set(true)
        operations.lanDocuments.shutdown()
        workPdfCopies.values.forEach(CancellationSignal::cancel)
        workPdfCopies.clear()
    }
}
