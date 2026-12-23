# ProducerRender reads the decoder texture after updateTexImage.
-keepclassmembers class com.tencent.qgame.animplayer.HardDecoder {
    android.graphics.SurfaceTexture glTexture;
}
