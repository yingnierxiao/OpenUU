package ren.onekb.openuu

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 双击判定与双指滚动累积的边界回归;与 HiLinkaRemoteSurface 的手势接线共用同一纯状态机。 */
class HiLinkaRemoteGesturesTest {
    /** 双指拖动永远保留滚轮语义，张合优先缩放，阈值内的抖动不能生成动作。 */
    @Test fun pinchAndWheelAreSeparatedBeforeSendingInput() {
        val gestures=HiLinkaRemoteGestures()
        assertEquals("",gestures.twoFingerKind(3f,4f,5f,16f))
        assertEquals("scroll",gestures.twoFingerKind(2f,0f,50f,16f))
        assertEquals("scroll",gestures.twoFingerKind(2f,-60f,0f,16f))
        assertEquals("zoom",gestures.twoFingerKind(30f,50f,50f,16f))
        assertEquals("zoom",gestures.twoFingerKind(-30f,0f,0f,16f))
    }

    @Test fun doubleTapRequiresProximityAndTimeout() {
        val gestures = HiLinkaRemoteGestures()
        // 没有任何轻点时不构成双击
        assertFalse(gestures.isSecondTap(1000, 100f, 100f))
        gestures.recordTapUp(1000, 100f, 100f)
        // 超时后只是普通轻点
        assertFalse(gestures.isSecondTap(1000 + 341, 100f, 100f))
        // 距离超限不算双击
        assertFalse(gestures.isSecondTap(1000 + 100, 100f + 39f, 100f))
        // 超时内且距离内构成双击
        assertTrue(gestures.isSecondTap(1000 + 100, 100f + 20f, 100f - 20f))
    }

    @Test fun recordTapUpRefreshesBaseline() {
        val gestures = HiLinkaRemoteGestures()
        gestures.recordTapUp(0, 0f, 0f)
        // 旧基准已超时,新基准生效
        assertFalse(gestures.isSecondTap(500, 300f, 300f))
        gestures.recordTapUp(500, 300f, 300f)
        assertTrue(gestures.isSecondTap(700, 310f, 305f))
    }

    @Test fun scrollAccumulateKeepsFractionAndEmitsIntegers() {
        val gestures = HiLinkaRemoteGestures()
        gestures.scrollBegin(100f, 100f)
        // 不足 1 的部分不发送,保留累计
        assertEquals(0f to 0f, gestures.scrollAccumulate(100.4f, 99.2f))
        // 与余量合并后越过整数阈值
        assertEquals(0f to -2f, gestures.scrollAccumulate(100.0f, 97.6f))
        // 大幅移动一次取整发送
        assertEquals(-12f to 29f, gestures.scrollAccumulate(88f, 127.6f))
    }

    @Test fun scrollBeginResetsAnchorAndFraction() {
        val gestures = HiLinkaRemoteGestures()
        gestures.scrollBegin(0f, 0f)
        gestures.scrollAccumulate(50.9f, 50.9f)
        // 重新锚定后旧余量不跨手势泄漏
        gestures.scrollBegin(200f, 200f)
        assertEquals(0f to 0f, gestures.scrollAccumulate(200.5f, 199.5f))
    }
}
