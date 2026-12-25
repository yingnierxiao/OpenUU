package ren.onekb.openuu

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.view.View

/** 客户端原生光标覆盖层；路径和画笔只创建一次，不进入视频编码和解码管线。 */
class HiLinkaRemoteCursor(context: Context, private val pointer: HiLinkaRemotePointer) : View(context) {
    private val scale = resources.displayMetrics.density
    private val outline = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE; style = Paint.Style.STROKE; strokeWidth = 1.5f; strokeJoin = Paint.Join.ROUND
    }
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.BLACK }
    private val arrow = Path().apply {
        moveTo(0f, 0f); lineTo(0f, 18f); lineTo(5.8f, 13f); lineTo(10f, 19.4f)
        lineTo(13.3f, 17.3f); lineTo(9f, 11.2f); lineTo(15.3f, 10.4f); close()
    }
    private val text = Path().apply {
        moveTo(0f, -9f); lineTo(0f, 9f)
        moveTo(-4f, -9f); lineTo(4f, -9f)
        moveTo(-4f, 9f); lineTo(4f, 9f)
    }
    private var textCursor = false

    init {
        isClickable = false; isFocusable = false
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    /** 远端仅通知光标形状，位置由同一触摸模型驱动。 */
    fun setKind(kind: String) {
        val next = kind == "ibeam" || kind == "text"
        if (next == textCursor) return
        textCursor = next
        invalidate()
    }

    /** 以箭头尖端作为热点，不在每帧绘制过程中分配临时对象。 */
    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val saved = canvas.save()
        canvas.translate(pointer.x * width, pointer.y * height)
        canvas.scale(scale, scale)
        if (textCursor) {
            canvas.drawPath(text, outline)
            fill.style = Paint.Style.STROKE; fill.strokeWidth = 0.7f
            canvas.drawPath(text, fill)
            fill.style = Paint.Style.FILL
        } else {
            canvas.drawPath(arrow, fill)
            canvas.drawPath(arrow, outline)
        }
        canvas.restoreToCount(saved)
    }
}
