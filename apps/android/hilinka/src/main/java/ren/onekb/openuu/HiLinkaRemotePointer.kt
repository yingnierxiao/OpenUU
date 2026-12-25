package ren.onekb.openuu

/** 光标和远端输入共用归一化位置，视图缩放时不改变点击落点。 */
class HiLinkaRemotePointer {
    var x = 0.5f; private set
    var y = 0.5f; private set

    /** 将纹理客户区中的触摸位置转换为有界比例，拒绝尚未布局或无效的输入。 */
    fun move(px: Float, py: Float, width: Int, height: Int): Boolean {
        if (width <= 0 || height <= 0 || !px.isFinite() || !py.isFinite()) return false
        x = (px / width).coerceIn(0f, 1f)
        y = (py / height).coerceIn(0f, 1f)
        return true
    }
}
