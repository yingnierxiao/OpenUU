package ren.onekb.openuu

interface NativeCallbackListener {
    fun onControl(json: String)
    fun onVideo(
        codec: Int,
        flags: Int,
        windowId: Int,
        timestampUs: Long,
        width: Int,
        height: Int,
        data: ByteArray
    )
    fun onAudio(
        codec: Int,
        flags: Int,
        channels: Int,
        sampleRate: Int,
        timestampUs: Long,
        data: ByteArray
    )
    fun onStatus(msg: String)
    fun onProbeResult(json: String)
}

