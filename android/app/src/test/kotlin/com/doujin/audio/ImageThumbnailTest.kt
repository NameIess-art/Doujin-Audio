package com.doujin.audio

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import com.doujin.audio.metadata.writeImageThumbnail
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ImageThumbnailTest {
    @get:Rule val temporary = TemporaryFolder()

    @Test fun `thumbnail preserves aspect and never upscales`() {
        val context = RuntimeEnvironment.getApplication()
        for ((width, height, expectedWidth, expectedHeight) in listOf(
            listOf(1200, 600, 640, 320), listOf(60, 90, 60, 90)
        )) {
            val source = temporary.newFile("${width}x${height}.png")
            val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            source.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            bitmap.recycle()
            val output = File(temporary.root, "${width}x${height}.part")
            assertTrue(writeImageThumbnail(context, source.path, output.path, 640, 88))
            val decoded = BitmapFactory.decodeFile(output.path)
            assertEquals(expectedWidth, decoded.width)
            assertEquals(expectedHeight, decoded.height)
            decoded.recycle()
        }
    }

    @Test fun `invalid image is an explicit absence`() {
        val source = temporary.newFile("invalid.jpg").apply { writeText("invalid") }
        assertFalse(writeImageThumbnail(RuntimeEnvironment.getApplication(), source.path,
            File(temporary.root, "invalid.part").path, 160, 88))
    }
}
