package ren.onekb.openuu

data class VideoTelemetry(
    val generation: Long = 0L,
    val codec: String = "-",
    val fps: Int = 0,
    val bitrateMbps: Double = 0.0,
    val width: Int = 0,
    val height: Int = 0,
    val actualWidth: Int = 0,
    val actualHeight: Int = 0,
    val decodedFrames: Long = 0L
)

