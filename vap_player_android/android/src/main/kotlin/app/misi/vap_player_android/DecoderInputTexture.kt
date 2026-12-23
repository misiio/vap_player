package app.misi.vap_player_android

import android.graphics.SurfaceTexture
import com.tencent.qgame.animplayer.HardDecoder
import com.tencent.qgame.animplayer.util.ALog
import java.lang.reflect.Field

private const val TAG = "VapPlayer.DecoderInputTexture"

// Tencent VAP 2.0.28 keeps the decoder's SurfaceTexture in the private field
// `glTexture` and exposes no accessor; consumer-rules.pro keeps that name for
// R8. Re-check both when upgrading the SDK: without the field, padded frames
// are drawn uncropped. Resolved once, and the failure is logged once.
private val inputTextureField: Field? by lazy {
    runCatching {
        HardDecoder::class.java.getDeclaredField("glTexture").apply { isAccessible = true }
    }.onFailure {
        ALog.e(TAG, "HardDecoder.glTexture unavailable; padded frames will not be cropped: $it")
    }.getOrNull()
}

/** The SurfaceTexture this decoder feeds; it can be replaced between plays. */
internal fun HardDecoder.inputTexture(): SurfaceTexture? =
    inputTextureField?.get(this) as? SurfaceTexture
