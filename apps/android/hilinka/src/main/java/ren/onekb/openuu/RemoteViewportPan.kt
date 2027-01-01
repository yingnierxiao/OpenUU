package ren.onekb.openuu

/** 键盘遮挡时远端视口的平移计算:保持画面缩放,让远程光标附近区域落在可见视口内。纯函数,便于脱离 Android 运行时回归。 */
object RemoteViewportPan {
    /**
     * 计算纹理相对可见视口的纵向平移量。
     * @param textureHeight 按视口宽度等比缩放后的纹理高度
     * @param visibleHeight 可见视口高度(键盘上方区域)
     * @param cursorY 远程光标归一化纵坐标 0..1
     * @return 非正平移量;纹理不超过视口或输入无效时返回 0,表示无需平移
     */
    fun offsetY(textureHeight: Float, visibleHeight: Float, cursorY: Float): Float {
        if (!textureHeight.isFinite() || !visibleHeight.isFinite()) return 0f
        if (visibleHeight <= 0f || textureHeight <= visibleHeight) return 0f
        val safeCursorY = if (cursorY.isFinite()) cursorY.coerceIn(0f, 1f) else 0.5f
        // 光标在视口内的位置 = 平移量 + cursorY * 纹理高;令其落在视口纵向中部。
        // 平移量为非正数,并夹紧到纹理不脱离视口范围的区间 [visibleHeight - textureHeight, 0]。
        val target = visibleHeight * 0.5f - safeCursorY * textureHeight
        return target.coerceIn(visibleHeight - textureHeight, 0f)
    }
}
