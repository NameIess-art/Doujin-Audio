package com.doujin.audio

import android.content.ContentProvider
import android.content.ContentValues
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import com.doujin.audio.metadata.CoverArtworkOperations
import com.doujin.audio.metadata.MediaMetadataOperations
import com.doujin.audio.storage.DocumentStorageOperations
import com.doujin.audio.storage.FileCacheOperations
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.io.File

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], manifest = Config.NONE)
class CoverArtworkSafDiscoveryTest {
    @get:Rule val temporary = TemporaryFolder()

    @Test
    fun `work preparation lists once and only copies the requested image`() {
        val (_, provider) = setup(extraFiles = listOf("work/sub/extra.jpg"))
        val operations = FileCacheOperations(RuntimeEnvironment.getApplication())
        val work = "$root::work"
        val rows = operations.discoverWorkSourcePaths(work)
        assertEquals(42, rows.count { it["isImage"] == true })
        assertEquals(emptyList<String>(), provider.opened)
        val source = rows.single { it["relativePath"] == "sub/extra.jpg" }["path"] as String
        val display = operations.covers.cacheWorkImage(work, source)
        assertEquals("work/sub/extra.jpg", File(requireNotNull(display)).readText())
        assertEquals(display, operations.covers.cacheWorkImage(work, source))
        assertEquals(null, operations.covers.cacheWorkImage(work, "$root/document/other%2Fcover.jpg"))
        assertEquals(listOf("work/sub/extra.jpg"), provider.opened)
        assertEquals(1, provider.directories.count { it == "work" })
        assertEquals(1, provider.directories.count { it == "work/sub" })
    }

    @Test
    fun `given sibling works when resolving a track cover then only its subtree is scanned`() {
        val (artwork, provider) = setup()
        val result = artwork.resolve("content://covers.test/document/voice", "$root::work", null)

        assertEquals("cover bytes", File(requireNotNull(result)).readText())
        assertEquals(listOf("root", "work"), provider.directories)
        assertEquals(listOf("work/cover.jpg"), provider.opened)
        assertFalse(provider.directories.contains("other"))
    }

    @Test
    fun `given many SAF candidates when requesting preferred then only one content stream opens`() {
        val (artwork, provider) = setup()
        val images = artwork.discover(root, null, "$root::work", false, preferredOnly = true)

        assertEquals(1, images.size)
        assertEquals(listOf("work/cover.jpg"), provider.opened)
        // The single-image path uses the directory projection for every other candidate.
        assertFalse(provider.documents.any { it.startsWith("work/image") })
        provider.opened.clear()
        val all = artwork.discover(root, null, "$root::work", false)
        assertEquals(41, all.size)
        assertEquals(40, provider.opened.size)
        assertEquals(images.first(), all.first())
    }

    @Test
    fun `given root has top priority cover when resolving or discovering preferred then subdirectories are skipped`() {
        val (artwork, provider) = setup(extraFiles = listOf("work/sub/extra.jpg"))
        val resolved = artwork.resolve("content://covers.test/document/voice", "$root::work", null)
        assertEquals("cover bytes", File(requireNotNull(resolved)).readText())
        assertFalse(provider.directories.contains("work/sub"))

        provider.directories.clear()
        val preferred = artwork.discover(root, null, "$root::work", recursive = true, preferredOnly = true)
        assertEquals(1, preferred.size)
        assertFalse(provider.directories.contains("work/sub"))

        provider.directories.clear()
        val all = artwork.discover(root, null, "$root::work", recursive = true, preferredOnly = false)
        assertEquals(42, all.size)
        assertEquals(listOf("root", "work", "work/sub"), provider.directories)
    }

    @Test
    fun `different tracks in the same work share one cached cover file and reuse folder listing cache`() {
        val (artwork, provider) = setup()
        val first = artwork.resolve("content://covers.test/document/track1", "$root::work", null)
        val second = artwork.resolve("content://covers.test/document/track2", "$root::work", null)

        assertEquals(first, second)
        assertEquals(listOf("work/cover.jpg"), provider.opened)
        // Second resolve hits the SAF folder cache without re-listing the work directory.
        assertEquals(1, provider.directories.count { it == "work" })
    }

    @Test
    fun `given root has non-cover exact preferred name when resolving then subdirectories are skipped`() {
        val (artwork, provider) = setup(
            extraFiles = listOf("alt/folder.jpg", "alt/sub/extra.jpg")
        )
        val resolved = artwork.resolve("content://covers.test/document/voice", "$root::alt", null)
        assertEquals("alt/folder.jpg", File(requireNotNull(resolved)).readText())
        assertFalse(provider.directories.contains("alt/sub"))
    }

    @Test
    fun `when local directory is readable but hides images under scoped storage then resolve and discover fall back to SAF`() {
        val emptyLocalDir = temporary.newFolder("scoped_empty")
        val (artwork, provider) = setup(resolveLocalFilePath = { emptyLocalDir.absolutePath })

        val resolved = artwork.resolve("content://covers.test/document/voice", "$root::work", "$root::work")
        assertEquals("cover bytes", File(requireNotNull(resolved)).readText())
        assertEquals(listOf("work/cover.jpg"), provider.opened)

        provider.opened.clear()
        val discovered = artwork.discover(root, null, "$root::work", recursive = false, preferredOnly = true)
        assertEquals(1, discovered.size)
        assertEquals("cover bytes", File(discovered.single().getValue("path")).readText())
    }

    @Test
    fun `when local directory exposes images then resolve and discover use local files without querying SAF`() {
        val localDir = temporary.newFolder("local_visible")
        val localCover = File(localDir, "cover.jpg").apply { writeText("local cover") }
        val (artwork, provider) = setup(resolveLocalFilePath = { localDir.absolutePath })

        val resolved = artwork.resolve("content://covers.test/document/voice", "$root::work", "$root::work")
        assertEquals(localCover.absolutePath, resolved)

        val discovered = artwork.discover(root, null, "$root::work", recursive = false, preferredOnly = true)
        assertEquals(1, discovered.size)
        assertEquals(localCover.absolutePath, discovered.single()["path"])
        assertEquals(emptyList<String>(), provider.directories)
        assertEquals(emptyList<String>(), provider.opened)
    }

    private fun setup(
        extraFiles: List<String> = emptyList(),
        resolveLocalFilePath: ((String) -> String?)? = null
    ): Pair<CoverArtworkOperations, ImagesProvider> {
        val context = RuntimeEnvironment.getApplication()
        val provider = ImagesProvider(temporary.newFolder(), extraFiles)
        registerTestDocumentProvider(context, "covers.test", provider)
        val storage = DocumentStorageOperations(context)
        val artwork = if (resolveLocalFilePath != null) {
            CoverArtworkOperations(
                context = context,
                storage = storage,
                metadata = MediaMetadataOperations(context, storage),
                resolveLocalFilePath = resolveLocalFilePath
            )
        } else {
            CoverArtworkOperations(context, storage, MediaMetadataOperations(context, storage))
        }
        return artwork to provider
    }

    private companion object { const val root = "content://covers.test/tree/root" }

    private class ImagesProvider(folder: File, extraFiles: List<String> = emptyList()) : ContentProvider() {
        val directories = mutableListOf<String>()
        val documents = mutableListOf<String>()
        val opened = mutableListOf<String>()
        private val files = (listOf("work/cover.jpg", "other/cover.jpg") +
            (0 until 40).map { "work/image$it.jpg" } + extraFiles).associateWith { id ->
            File(folder, id.replace('/', '_')).apply { writeText(if (id == "work/cover.jpg") "cover bytes" else id) }
        }
        private val topDirectories = files.keys
            .map { it.substringBefore('/') }
            .distinct()
        private val subdirectories = files.keys
            .map { it.substringBeforeLast('/') }
            .filter { it.contains('/') }
            .distinct()

        override fun onCreate() = true
        override fun getType(uri: Uri) = "image/jpeg"
        override fun insert(uri: Uri, values: ContentValues?): Uri? = null
        override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?) = 0
        override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?) = 0
        override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
            val id = DocumentsContract.getDocumentId(uri)
            opened += id
            return ParcelFileDescriptor.open(files.getValue(id), ParcelFileDescriptor.MODE_READ_ONLY)
        }

        override fun query(uri: Uri, projection: Array<out String>?, selection: String?,
            selectionArgs: Array<out String>?, sortOrder: String?): MatrixCursor {
            val id = DocumentsContract.getDocumentId(uri)
            val children = uri.lastPathSegment == "children"
            if (children) directories += id else documents += id
            val ids = if (!children) listOf(id) else if (id == "root") topDirectories
                else subdirectories.filter { it.substringBeforeLast('/') == id } +
                    files.keys.filter { it.substringBeforeLast('/') == id }
            val columns = projection ?: arrayOf("document_id", "_display_name", "mime_type", "_size", "last_modified", "flags")
            return MatrixCursor(columns).apply {
                for (entry in ids) addRow(columns.map { column ->
                    when (column) {
                        "document_id" -> entry
                        "_display_name" -> entry.substringAfterLast('/')
                        "mime_type" -> if (entry in files) "image/jpeg" else DocumentsContract.Document.MIME_TYPE_DIR
                        "_size" -> files[entry]?.length() ?: 0L
                        "last_modified" -> 1000L
                        "flags" -> 0
                        else -> null
                    }
                })
            }
        }
    }
}
