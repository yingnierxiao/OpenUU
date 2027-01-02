package ren.onekb.openuu

import kotlin.math.min

/** 画面与光标共用的缩放几何；双指焦点固定在相同远端像素，平移始终保留有效画面。 */
class RemoteViewportTransform {
    var zoom = 1f; private set
    var left = 0f; private set
    var top = 0f; private set
    var width = 1f; private set
    var height = 1f; private set
    private var viewportWidth = 1f
    private var viewportHeight = 1f
    private var baseWidth = 1f
    private var aspect = 1f
    private var initialized = false

    /** 旋转和键盘避让只更新视口，保留用户缩放和当前画面中心。 */
    fun layout(w: Int, h: Int, ratio: Float, keyboard: Boolean, cursorY: Float) {
        if (w <= 0 || h <= 0 || !ratio.isFinite() || ratio <= 0) return
        val centerX = (viewportWidth / 2 - left) / width
        val centerY = (viewportHeight / 2 - top) / height
        viewportWidth = w.toFloat(); viewportHeight = h.toFloat(); aspect = ratio
        baseWidth = if (keyboard) viewportWidth else min(viewportWidth, viewportHeight * aspect)
        width = baseWidth * zoom; height = width / aspect
        left = if (initialized) viewportWidth / 2 - centerX * width else (viewportWidth - width) / 2
        top = if (keyboard) RemoteViewportPan.offsetY(height, viewportHeight, cursorY)
            else if (initialized) viewportHeight / 2 - centerY * height else (viewportHeight - height) / 2
        initialized = true
        clamp()
    }

    /** 捏合以手指焦点为锚点，避免缩放时远端输入位置漂移。 */
    fun scaleAt(factor: Float, x: Float, y: Float) {
        if (!initialized || !factor.isFinite() || factor <= 0 || !x.isFinite() || !y.isFinite()) return
        val next = (zoom * factor).coerceIn(1f, 4f)
        val ratio = next / zoom
        left = x - (x - left) * ratio; top = y - (y - top) * ratio
        zoom = next; width = baseWidth * zoom; height = width / aspect
        clamp()
    }

    fun panBy(dx: Float, dy: Float) {
        if (!dx.isFinite() || !dy.isFinite()) return
        left += dx; top += dy; clamp()
    }

    fun followCursor(y: Float) {
        if (!y.isFinite()) return
        top = RemoteViewportPan.offsetY(height, viewportHeight, y)
        clamp()
    }

    /** 使用同一个矩形反变换；按下必须落在画面内，拖拽释放才允许夹紧边缘。 */
    fun contains(x: Float, y: Float) = x >= left && x <= left + width && y >= top && y <= top + height
    fun normalizedX(x: Float) = ((x - left) / width).coerceIn(0f, 1f)
    fun normalizedY(y: Float) = ((y - top) / height).coerceIn(0f, 1f)

    private fun clamp() {
        left = if (width <= viewportWidth) (viewportWidth - width) / 2 else left.coerceIn(viewportWidth - width, 0f)
        top = if (height <= viewportHeight) (viewportHeight - height) / 2 else top.coerceIn(viewportHeight - height, 0f)
    }
}
