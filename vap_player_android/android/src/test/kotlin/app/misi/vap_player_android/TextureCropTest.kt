package app.misi.vap_player_android

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TextureCropTest {
    private val matrix = FloatArray(16).apply {
        this[0] = 1f
        this[5] = -1f
        this[10] = 1f
        this[13] = 1f
        this[15] = 1f
    }

    @Test fun mapsBothPlanesWithoutAccumulatingOrFlipping() {
        matrix[0] = 1504f / 1536f
        assertTrue(hasHorizontalCrop(matrix))
        val source = floatArrayOf(0f, 0f, 750f / 1504, 1f, 754f / 1504, 0f, 1f, 1f)
        val target = FloatArray(8)
        repeat(3) { mapHorizontalCrop(source, target, matrix) }
        assertArrayEquals(
            floatArrayOf(0f, 0f, 750f / 1536, 1f, 754f / 1536, 0f, 1504f / 1536, 1f),
            target, 0.000001f
        )
    }

    @Test fun respectsOffsetAndSkipsUncroppedAndRotatedFrames() {
        assertFalse(hasHorizontalCrop(matrix))
        matrix[0] = 0.75f
        matrix[12] = 0.125f
        val target = FloatArray(4)
        mapHorizontalCrop(floatArrayOf(0f, 1f, 1f, 0f), target, matrix)
        assertArrayEquals(floatArrayOf(0.125f, 1f, 0.875f, 0f), target, 0.000001f)
        matrix[4] = 1f
        assertFalse(hasHorizontalCrop(matrix))
    }
}
