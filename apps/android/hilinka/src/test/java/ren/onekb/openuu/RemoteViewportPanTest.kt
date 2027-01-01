package ren.onekb.openuu

import org.junit.Assert.assertEquals
import org.junit.Test

/** 键盘平移计算回归:光标区域必须留在可见视口内,非法输入不得产生NaN或越界。 */
class RemoteViewportPanTest {
    @Test fun fitsWithoutPanWhenTextureWithinViewport() {
        assertEquals(0f, RemoteViewportPan.offsetY(400f, 500f, 0.9f), 0.0001f)
    }

    @Test fun centersCursorWhenTextureTallerThanViewport() {
        // 纹理高1000,视口高400,光标在0.5:平移 200-500=-300,光标恰在视口中部。
        assertEquals(-300f, RemoteViewportPan.offsetY(1000f, 400f, 0.5f), 0.0001f)
        // 光标贴近底部0.9:平移 200-900=-700,夹紧到下限 -600,光标仍落在视口内(位置300)。
        assertEquals(-600f, RemoteViewportPan.offsetY(1000f, 400f, 0.9f), 0.0001f)
    }

    @Test fun clampsToViewportEdges() {
        // 光标在顶部0.05:平移 200-50=150,夹紧到上限0,纹理顶部对齐视口顶部。
        assertEquals(0f, RemoteViewportPan.offsetY(1000f, 400f, 0.05f), 0.0001f)
        // 极端底部0.99:平移 200-990=-790,夹紧到下限-600,保证纹理底部不脱离视口。
        assertEquals(-600f, RemoteViewportPan.offsetY(1000f, 400f, 0.99f), 0.0001f)
    }

    @Test fun invalidInputsNeverProduceNaN() {
        assertEquals(0f, RemoteViewportPan.offsetY(Float.NaN, 400f, 0.5f), 0.0001f)
        assertEquals(0f, RemoteViewportPan.offsetY(1000f, Float.NaN, 0.5f), 0.0001f)
        assertEquals(0f, RemoteViewportPan.offsetY(1000f, 0f, 0.5f), 0.0001f)
        // 光标非法时按中部处理,不得产生NaN。
        assertEquals(-300f, RemoteViewportPan.offsetY(1000f, 400f, Float.NaN), 0.0001f)
    }
}
