package app.misi.vap_player_android

import android.graphics.Bitmap
import android.graphics.Matrix
import android.media.MediaMetadataRetriever
import android.os.Build
import java.io.ByteArrayOutputStream
import java.io.IOException

internal object PackedFrameDecoder {
    private const val MAX_FRAME_PIXELS = 8_388_608L

    fun decode(path: String): ByteArray {
        if (path.isEmpty()) {
            throw FlutterError("invalid_argument", "Expected a local video path.")
        }
        try {
            return decodePng(path)
        } catch (_: IOException) {
            throw FlutterError("decode_failed", "Could not decode the packed video frame.")
        } catch (_: RuntimeException) {
            throw FlutterError("decode_failed", "Could not decode the packed video frame.")
        }
    }

    private fun decodePng(path: String): ByteArray {
        val retriever = MediaMetadataRetriever()
        var frame: Bitmap? = null
        var packedFrame: Bitmap? = null
        try {
            retriever.setDataSource(path)
            val width = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                ?.toIntOrNull()
            val height = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                ?.toIntOrNull()
            if (width == null || height == null || !fitsPixelLimit(width, height)) {
                throw IOException("Invalid or oversized video dimensions.")
            }

            frame = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val params = MediaMetadataRetriever.BitmapParams()
                params.preferredConfig = Bitmap.Config.ARGB_8888
                retriever.getFrameAtIndex(0, params)
            } else {
                retriever.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST)
            }
            if (frame == null || !fitsPixelLimit(frame.width, frame.height)) {
                throw IOException("Missing or oversized video frame.")
            }

            val rotation = retriever.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION,
            )?.toInt() ?: 0
            // The retriever applies rotation metadata to the decoded frame.
            packedFrame = if (rotation == 0) {
                frame
            } else {
                val transform = Matrix()
                transform.setRotate(-rotation.toFloat())
                Bitmap.createBitmap(frame, 0, 0, frame.width, frame.height, transform, false)
            }
            if (packedFrame.width != width || packedFrame.height != height) {
                throw IOException("Decoded frame dimensions differ from the packed video.")
            }

            val png = ByteArrayOutputStream()
            if (!packedFrame.compress(Bitmap.CompressFormat.PNG, 100, png)) {
                throw IOException("Could not encode the packed frame as PNG.")
            }
            return png.toByteArray()
        } finally {
            if (packedFrame !== frame) {
                packedFrame?.recycle()
            }
            frame?.recycle()
            retriever.release()
        }
    }

    private fun fitsPixelLimit(width: Int, height: Int): Boolean =
        width > 0 && height > 0 && width.toLong() * height <= MAX_FRAME_PIXELS
}
