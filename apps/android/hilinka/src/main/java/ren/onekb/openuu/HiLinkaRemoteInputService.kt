package ren.onekb.openuu

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.graphics.Path
import android.os.Bundle
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import org.json.JSONObject

/** 仅在用户允许被控且私网租约有效时执行输入，不采集辅助功能事件。 */
class HiLinkaRemoteInputService : AccessibilityService() {
    companion object { @Volatile var active: HiLinkaRemoteInputService? = null; private set }
    private var drag: Path? = null
    private var dragStarted=0L
    private var dragPoints=0
    override fun onServiceConnected() { active = this }
    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}
    override fun onInterrupt() { drag = null }
    override fun onDestroy() { if (active === this) active = null; super.onDestroy() }
    fun input(event: JSONObject) {
        if (!HiLinkaRemoteSession.isHostAuthorized()) return
        when (event.optString("type")) {
            "mouse" -> {
                val x=event.optDouble("x").toFloat(); val y=event.optDouble("y").toFloat()
                if(!x.isFinite()||!y.isFinite()||x<0||y<0||x>resources.displayMetrics.widthPixels||y>resources.displayMetrics.heightPixels)return
                when (event.optInt("event_type")) {
                    1 -> {drag=Path().apply { moveTo(x,y) };dragStarted=android.os.SystemClock.uptimeMillis();dragPoints=0}
                    3 -> if(dragPoints++<2048)drag?.lineTo(x,y)
                    2 -> { val path=drag ?: return;path.lineTo(x,y);drag=null;dispatchGesture(GestureDescription.Builder().addStroke(GestureDescription.StrokeDescription(path,0,(android.os.SystemClock.uptimeMillis()-dragStarted).coerceIn(1,10000))).build(),null,null) }
                }
            }
            "scroll" -> {
                val x=event.optDouble("x").toFloat();val y=event.optDouble("y").toFloat()
                val dx=event.optDouble("delta_x").toFloat();val dy=event.optDouble("delta_y").toFloat()
                if(!listOf(x,y,dx,dy).all{it.isFinite()})return
                val width=resources.displayMetrics.widthPixels.toFloat();val height=resources.displayMetrics.heightPixels.toFloat()
                val path=Path().apply {moveTo(x.coerceIn(1f,width),y.coerceIn(1f,height));lineTo((x-dx).coerceIn(1f,width),(y-dy).coerceIn(1f,height))}
                dispatchGesture(GestureDescription.Builder().addStroke(GestureDescription.StrokeDescription(path,0,180)).build(),null,null)
            }
            "text_commit" -> {
                val node=rootInActiveWindow?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT) ?: return
                try { val text=event.optString("text");if (text.length<=4096) {
                    val current=node.text?.toString().orEmpty();val start=node.textSelectionStart.coerceIn(0,current.length);val end=node.textSelectionEnd.coerceIn(start,current.length)
                    node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT,Bundle().apply {putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,current.replaceRange(start,end,text))})
                }} finally { @Suppress("DEPRECATION") node.recycle() }
            }
            "key" -> if (event.optBoolean("is_down")) when(event.optInt("key_code")) {53->performGlobalAction(GLOBAL_ACTION_BACK);115->performGlobalAction(GLOBAL_ACTION_HOME)}
        }
    }
}
