package ren.onekb.openuu

import org.junit.Assert.*
import org.junit.Test

/** 验证绘制光标与触摸输入共用的真实位置模型。 */
class HiLinkaRemotePointerTest {
    /** 帧头使用两倍逻辑尺寸，不能直接作为鼠标输入范围，否则点击会放大两倍。 */
    @Test fun frameHeaderDimensionsAreConvertedToHostLogicalPoints() {
        val pointer=HiLinkaRemotePointer()
        pointer.reportedSize(2992,1934)
        assertTrue(pointer.move(360f,232f,1440,928))
        assertEquals(374f,pointer.remoteX,0.001f)
        assertEquals(241.75f,pointer.remoteY,0.001f)
        pointer.reportedSize(0,0)
        assertEquals(374f,pointer.remoteX,0.001f)
        assertTrue(pointer.move(720f,464f,1440,928))
        assertEquals(748f,pointer.remoteX,0.001f)
        assertEquals(483.5f,pointer.remoteY,0.001f)
    }
    /** 首次显示即有光标，屏幕缩放后仍按比例映射远端逻辑坐标。 */
    @Test fun pointerUsesTheSameNormalizedPositionAsRemoteInput() {
        val pointer=HiLinkaRemotePointer()
        assertEquals(0.5f,pointer.x,0f);assertEquals(0.5f,pointer.y,0f)
        assertTrue(pointer.move(240f,90f,480,360))
        assertEquals(960f,pointer.x*1920,0f);assertEquals(270f,pointer.y*1080,0f)
        assertTrue(pointer.move(480f,180f,960,720))
        assertEquals(960f,pointer.x*1920,0f);assertEquals(270f,pointer.y*1080,0f)
    }
    /** 拖拽离开视频边界时保持合法落点，无效布局不能污染已有位置。 */
    @Test fun pointerRejectsInvalidInputAndClampsDragging() {
        val pointer=HiLinkaRemotePointer()
        assertTrue(pointer.move(-20f,500f,480,360))
        assertEquals(0f,pointer.x,0f);assertEquals(1f,pointer.y,0f)
        assertFalse(pointer.move(Float.NaN,0f,480,360))
        assertFalse(pointer.move(0f,0f,0,360))
        assertEquals(0f,pointer.x,0f);assertEquals(1f,pointer.y,0f)
    }
}
