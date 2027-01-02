package ren.onekb.openuu

import kotlin.math.hypot

/** 远端手势纯状态机:双击判定与双指滚动增量累积。
 *  视图层只负责喂入触点坐标并发送结果,判定逻辑不依赖 Android,可独立单元测试。
 *  双击参数与 iOS 参考实现保持一致:340ms 内且间距不超过 38px 视为第二次轻点。 */
class HiLinkaRemoteGestures(
    private val doubleTapTimeoutMs: Long = 340,
    private val doubleTapSlopPx: Float = 38f,
) {
    private var lastTapUpAt = -1L
    private var lastTapX = 0f
    private var lastTapY = 0f
    private var anchorX = 0f
    private var anchorY = 0f
    private var accumX = 0f
    private var accumY = 0f

    /** 双指张合判为缩放，同向移动判为滚轮；与当前缩放倍数无关。调用方锁定判定到本次手势结束。 */
    fun twoFingerKind(spanDelta: Float, dx: Float, dy: Float, threshold: Float): String = when {
        kotlin.math.abs(spanDelta) > threshold -> "zoom"
        hypot(dx.toDouble(), dy.toDouble()) > threshold -> "scroll"
        else -> ""
    }

    /** 判断本次按下是否构成双击的第二次轻点;不改变记录,记录统一由 recordTapUp 完成。 */
    fun isSecondTap(nowMs: Long, x: Float, y: Float): Boolean {
        if (lastTapUpAt < 0) return false
        if (nowMs - lastTapUpAt !in 0..doubleTapTimeoutMs) return false
        val distance = hypot((x - lastTapX).toDouble(), (y - lastTapY).toDouble()).toFloat()
        return distance <= doubleTapSlopPx
    }

    /** 记录一次快速轻点的结束位置,作为下一次双击判定的基准。 */
    fun recordTapUp(nowMs: Long, x: Float, y: Float) {
        lastTapUpAt = nowMs
        lastTapX = x
        lastTapY = y
    }

    /** 进入双指滚动:以当前 centroid 为锚点并清空未发送的余量。 */
    fun scrollBegin(x: Float, y: Float) {
        anchorX = x
        anchorY = y
        accumX = 0f
        accumY = 0f
    }

    /** 喂入新的 centroid,返回本次应发送的整数滚轮增量;不足 1 的部分保留到下次累计。 */
    fun scrollAccumulate(x: Float, y: Float): Pair<Float, Float> {
        accumX += x - anchorX
        accumY += y - anchorY
        anchorX = x
        anchorY = y
        val outX = accumX.toInt().toFloat()
        val outY = accumY.toInt().toFloat()
        accumX -= outX
        accumY -= outY
        return outX to outY
    }
}
