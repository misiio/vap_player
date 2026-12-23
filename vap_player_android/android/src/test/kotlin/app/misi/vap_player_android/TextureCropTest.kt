package app.misi.vap_player_android

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TextureCropTest {
    /**
     * A SurfaceTexture transform as Android builds it for a [paddedWidth] x
     * [paddedHeight] frame whose visible region is the top-left
     * [width] x [height]: crop first, then the vertical flip.
     */
    private fun transform(width: Int, height: Int, paddedWidth: Int, paddedHeight: Int) =
        FloatArray(16).apply {
            val sx = width.toFloat() / paddedWidth
            val sy = height.toFloat() / paddedHeight
            val ty = (paddedHeight - height).toFloat() / paddedHeight
            this[0] = sx
            this[5] = -sy
            this[10] = 1f
            this[13] = 1f - ty
            this[15] = 1f
        }

    private fun Crop.map(vararg uv: Float) = FloatArray(uv.size).also { applyTo(uv, it) }

    @Test fun unpaddedFrameHasNoCrop() {
        assertNull(Crop.from(transform(750, 1334, 750, 1334)))
    }

    @Test fun paddedWidthCropsBothPlanesWithoutAccumulating() {
        val crop = Crop.from(transform(1504, 1334, 1536, 1334))!!
        // RGB on the left, alpha on the right of a 1504-wide packed frame.
        val source = floatArrayOf(0f, 0f, 750f / 1504, 1f, 754f / 1504, 0f, 1f, 1f)
        val target = FloatArray(8)
        repeat(3) { crop.applyTo(source, target) }
        assertArrayEquals(
            floatArrayOf(0f, 0f, 750f / 1536, 1f, 754f / 1536, 0f, 1504f / 1536, 1f),
            target, EPSILON,
        )
    }

    @Test fun paddedHeightCropsTheBottomEdgeWithoutFlipping() {
        val crop = Crop.from(transform(750, 1334, 750, 1344))!!
        assertArrayEquals(
            floatArrayOf(0f, 0f, 1f, 1334f / 1344, 0.5f, 0.5f * 1334 / 1344),
            crop.map(0f, 0f, 1f, 1f, 0.5f, 0.5f), EPSILON,
        )
    }

    @Test fun paddedWidthAndHeightCropTogether() {
        val crop = Crop.from(transform(1504, 1334, 1536, 1344))!!
        assertArrayEquals(
            floatArrayOf(1504f / 1536, 1334f / 1344),
            crop.map(1f, 1f), EPSILON,
        )
    }

    @Test fun keepsTheHalfTexelOffset() {
        val matrix = transform(1504, 1334, 1536, 1334).apply { this[0] = 0.75f; this[12] = 0.125f }
        assertArrayEquals(
            floatArrayOf(0.125f, 1f, 0.875f, 0f),
            Crop.from(matrix)!!.map(0f, 1f, 1f, 0f), EPSILON,
        )
    }

    @Test fun rotatedOrMirroredFramesAreLeftAlone() {
        val padded = transform(1504, 1334, 1536, 1344)
        assertNull(Crop.from(padded.copyOf().apply { this[1] = 1f; this[4] = -1f }))
        assertNull(Crop.from(padded.copyOf().apply { this[0] = -this[0] }))
        assertNull(Crop.from(padded.copyOf().apply { this[5] = -this[5] }))
    }

    private companion object {
        const val EPSILON = 0.000001f
    }
}
