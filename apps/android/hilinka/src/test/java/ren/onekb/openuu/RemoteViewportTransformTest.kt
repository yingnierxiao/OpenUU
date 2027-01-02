package ren.onekb.openuu

import org.junit.Assert.*
import org.junit.Test

class RemoteViewportTransformTest {
    /** 竖屏黑边只属于指针触控板，直接触控仍须命中实际画面。 */
    @Test fun portraitLetterboxAndZoomedClicksUseSameGeometry() {
        val v = RemoteViewportTransform(); v.layout(400, 800, 2f, false, .5f)
        assertEquals(300f, v.top, .001f)
        assertFalse(v.contains(200f, 200f)); assertTrue(v.contains(100f, 350f))
        assertEquals(.25f, v.normalizedX(100f), .001f)
        assertEquals(.25f, v.normalizedY(350f), .001f)
        v.scaleAt(3f, 200f, 400f)
        assertEquals(.5f, v.normalizedX(200f), .001f)
        assertEquals(.5f, v.normalizedY(400f), .001f)
        v.panBy(100f, 0f)
        assertEquals(5f / 12f, v.normalizedX(200f), .001f)
    }
    /** 足够大的画面缩放时，任意焦点对应的远端像素保持不变。 */
    @Test fun pinchAnchorRemainsOnSameRemotePixel() {
        val v = RemoteViewportTransform(); v.layout(800, 400, 2f, false, .5f)
        val x = v.normalizedX(300f); val y = v.normalizedY(120f)
        v.scaleAt(2f, 300f, 120f)
        assertEquals(x, v.normalizedX(300f), .001f); assertEquals(y, v.normalizedY(120f), .001f)
        v.panBy(-80f, -40f)
        assertEquals(x + .05f, v.normalizedX(300f), .001f)
        assertEquals(y + .05f, v.normalizedY(120f), .001f)
    }
    @Test fun limitsRotationAndKeyboardKeepValidViewport() {
        val v = RemoteViewportTransform(); v.layout(800, 400, 2f, false, .5f)
        v.scaleAt(100f, 400f, 200f); assertEquals(4f, v.zoom, 0f)
        v.panBy(-100000f, -100000f)
        assertEquals(1f, v.normalizedX(800f), .001f); assertEquals(1f, v.normalizedY(400f), .001f)
        v.layout(400, 800, 2f, false, .5f); assertEquals(4f, v.zoom, 0f)
        v.scaleAt(.001f, 200f, 400f); assertEquals(1f, v.zoom, 0f)
        v.layout(800, 120, 2f, true, .9f)
        assertEquals(800f, v.width, .001f); assertTrue(v.top < 0)
        v.followCursor(.1f); assertEquals(0f, v.top, .001f)
        v.scaleAt(Float.NaN, 0f, 0f); assertEquals(1f, v.zoom, 0f)
    }
}
