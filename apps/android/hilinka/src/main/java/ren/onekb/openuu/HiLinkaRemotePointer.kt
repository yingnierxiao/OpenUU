package ren.onekb.openuu

/** 光标和远端输入共用归一化位置，视图缩放时不改变点击落点。 */
class HiLinkaRemotePointer {
    var x = 0.5f; private set
    var y = 0.5f; private set
    private var logicalWidth = 1f
    private var logicalHeight = 1f
    val remoteX: Float get() = x * logicalWidth
    val remoteY: Float get() = y * logicalHeight

    /** 以当前帧头的尺寸更新输入坐标范围，不使用可能降采样的解码器输出尺寸。 */
    fun reportedSize(width: Int, height: Int) {
        if (width <= 0 || height <= 0) return
        // OpenUU 帧头约定为两倍逻辑尺寸，与独立 Android、Mac 和 Windows 查看器保持一致。
        logicalWidth = width / 2f
        logicalHeight = height / 2f
    }

    /** 相对模式只累加手指位移，抬起再落下时不会让远端光标跳转。 */
    fun moveRelative(dx: Float, dy: Float, width: Int, height: Int): Boolean {
        if (width <= 0 || height <= 0 || !dx.isFinite() || !dy.isFinite()) return false
        x = (x + dx / width).coerceIn(0f, 1f)
        y = (y + dy / height).coerceIn(0f, 1f)
        return true
    }

    /** 将纹理客户区中的触摸位置转换为有界比例，拒绝尚未布局或无效的输入。 */
    fun move(px: Float, py: Float, width: Int, height: Int): Boolean {
        if (width <= 0 || height <= 0 || !px.isFinite() || !py.isFinite()) return false
        x = (px / width).coerceIn(0f, 1f)
        y = (py / height).coerceIn(0f, 1f)
        return true
    }
}
