package app.misi.vap_player_android

/**
 * Maps VAP texture coordinates on a padded frame onto its visible region.
 *
 * Hardware decoders may hand back a frame wider or taller than the video; the
 * SurfaceTexture transform matrix then carries the crop. VAP builds top-left
 * UVs that already account for the matrix's Y flip, so only the crop part is
 * applied here: `u' = scaleX * u + offsetX`, `v' = scaleY * v + offsetY`.
 */
internal data class Crop(
    val scaleX: Float,
    val offsetX: Float,
    val scaleY: Float,
    val offsetY: Float,
) {
    /** Maps [source] into [target]; always from the original coordinates, so nothing accumulates. */
    fun applyTo(source: FloatArray, target: FloatArray) {
        for (i in source.indices step 2) {
            target[i] = scaleX * source[i] + offsetX
            target[i + 1] = scaleY * source[i + 1] + offsetY
        }
    }

    companion object {
        // Column-major 4x4 indices of the SurfaceTexture transform matrix.
        private const val SCALE_X = 0
        private const val SKEW_Y = 1
        private const val SKEW_X = 4
        private const val SCALE_Y = 5
        private const val OFFSET_X = 12
        private const val OFFSET_Y = 13

        /**
         * Returns the crop carried by a SurfaceTexture transform [matrix], or
         * null when the frame is not padded. Rotated or mirrored matrices also
         * return null: VAP's coordinates are left as they are.
         */
        fun from(matrix: FloatArray): Crop? {
            if (matrix[SKEW_Y] != 0f || matrix[SKEW_X] != 0f) return null
            // Unpadded frames give scale 1 / offset 0 in x, and the bare flip
            // (scale -1, offset 1) in y.
            val scaleX = matrix[SCALE_X]
            val flippedScaleY = matrix[SCALE_Y]
            if (scaleX <= 0f || flippedScaleY >= 0f) return null
            // v' = m5 * (1 - v) + m13, with VAP's v already flipped.
            val crop = Crop(
                scaleX = scaleX,
                offsetX = matrix[OFFSET_X],
                scaleY = -flippedScaleY,
                offsetY = flippedScaleY + matrix[OFFSET_Y],
            )
            return crop.takeUnless { it.isIdentity() }
        }
    }

    // Plain float comparison, so -0f counts as 0f (data class equals would not).
    private fun isIdentity() = scaleX == 1f && offsetX == 0f && scaleY == 1f && offsetY == 0f
}
