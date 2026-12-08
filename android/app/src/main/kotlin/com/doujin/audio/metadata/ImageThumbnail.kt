package com.doujin.audio.metadata

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream

internal fun writeImageThumbnail(
    context: Context,
    source: String,
    destination: String,
    maxEdge: Int,
    quality: Int
): Boolean {
    require(maxEdge in 1..4096 && quality in 1..100)
    fun open(): InputStream? = if (source.startsWith("content://")) {
        context.contentResolver.openInputStream(Uri.parse(source))
    } else FileInputStream(source)
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    val boundsInput = open() ?: return false
    boundsInput.use { BitmapFactory.decodeStream(it, null, bounds) }
    val size = calculateVideoFrameSize(bounds.outWidth, bounds.outHeight, maxEdge) ?: return false
    var sample = 1
    while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxEdge) sample *= 2
    val options = BitmapFactory.Options().apply { inSampleSize = sample }
    val decoded = open()?.use { BitmapFactory.decodeStream(it, null, options) } ?: return false
    var thumbnail: Bitmap? = null
    try {
        thumbnail = if (decoded.width == size.width && decoded.height == size.height) decoded
            else Bitmap.createScaledBitmap(decoded, size.width, size.height, true)
        val target = File(destination)
        target.parentFile?.mkdirs()
        FileOutputStream(target).use { output ->
            check(thumbnail.compress(Bitmap.CompressFormat.JPEG, quality, output)) { "Thumbnail encoding failed" }
        }
        return target.length() > 0
    } finally {
        if (thumbnail !== decoded) thumbnail?.recycle()
        decoded.recycle()
    }
}
