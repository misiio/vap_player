# DecoderInputTexture.kt reads this private field by reflection to get the
# decoder's SurfaceTexture transform (padded-frame crop).
-keepclassmembers class com.tencent.qgame.animplayer.HardDecoder {
    android.graphics.SurfaceTexture glTexture;
}
