package app.misi.vap_player_android

// VAP uses top-left UVs and already accounts for the SurfaceTexture Y flip.
// Only adjust axis-aligned horizontal crops; leave rotation and mirroring alone.
internal fun hasHorizontalCrop(matrix: FloatArray): Boolean =
    matrix[1] == 0f && matrix[4] == 0f && matrix[0] > 0f && matrix[0] < 1f

internal fun mapHorizontalCrop(source: FloatArray, target: FloatArray, matrix: FloatArray) {
    // Always map the original packed-frame coordinates, never the prior frame.
    for (i in source.indices step 2) {
        target[i] = matrix[0] * source[i] + matrix[12]
        target[i + 1] = source[i + 1]
    }
}
