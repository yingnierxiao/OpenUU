package ren.onekb.openuu

import android.app.Activity
import android.graphics.Color
import android.graphics.SurfaceTexture
import android.view.MotionEvent
import android.view.Surface
import android.view.TextureView
import android.widget.FrameLayout
import org.json.JSONObject

/** 解码与输入均留在原生层，以 Activity 内容视口挂载远程画面。 */
class HiLinkaRemoteSurface(private val activity:Activity,private val handle:Long,private val windowId:Int) : TextureView.SurfaceTextureListener {
    val container=FrameLayout(activity).apply {setBackgroundColor(Color.BLACK)}
    private val texture=TextureView(activity)
    private val pointer=HiLinkaRemotePointer()
    private val cursor=HiLinkaRemoteCursor(activity,pointer)
    private var relative=false
    private var cursorVisible=true
    /** 键盘遮挡平移模式:Rune 上报的可视矩形已避开键盘,纹理按宽度放大并随远程光标平移。 */
    private var keyboardPan=false
    /** 最近一次被控端光标归一化纵坐标,由 cursor_position 事件更新。 */
    private var cursorYNorm=0.5f
    private var pressed=false
    private var touchX=0f
    private var touchY=0f
    private var downX=0f
    private var downY=0f
    private var downAt=0L
    private var moved=false
    private var touching=false
    /** 双击与双指滚动的纯状态机;判定逻辑独立可测。 */
    private val gestures=HiLinkaRemoteGestures()
    /** 当前轻点序列的点击计数,第二次快速轻点为 2。 */
    private var clickCount=1
    /** 双指滚动进行中;期间单指不再驱动拖拽。 */
    private var scrolling=false
    private val longPress=Runnable {if(relative&&touching&&!moved&&!released){pressed=true;sendPointer(1)}}
    private val touchSlop=android.view.ViewConfiguration.get(activity).scaledTouchSlop
    private var aspect=1f
    private var output:Surface?=null
    private var released=false
    private var hasFrame=false
    private var lastRect:JSONObject?=null
    private var viewport:android.view.View?=null
    private val viewportChanged=android.view.View.OnLayoutChangeListener {_,_,_,_,_,_,_,_,_->lastRect?.let{layout(it)}}
    private val decoder=VideoDecoderSurface(onTelemetry={stats->activity.runOnUiThread {
        if(released)return@runOnUiThread
        pointer.reportedSize(stats.width,stats.height)
        hasFrame=true
        aspect=stats.actualWidth.coerceAtLeast(1).toFloat()/stats.actualHeight.coerceAtLeast(1)
        if(keyboardPan)applyPan()else fit()
    }},onRequestKeyframe={OpenUUNativeBridge.nativeRequestKeyframe(handle,windowId)})
    init {
        texture.surfaceTextureListener=this
        container.addView(texture)
        container.addView(cursor)
        container.addOnLayoutChangeListener {_,_,_,_,_,_,_,_,_->releasePointer();if(keyboardPan)applyPan()else fit()}
        texture.setOnTouchListener {view,event->
            if(released||!hasFrame)return@setOnTouchListener false
            when(event.actionMasked) {
                MotionEvent.ACTION_DOWN->{
                    touchX=event.x;touchY=event.y;downX=touchX;downY=touchY;downAt=event.eventTime;moved=false;touching=true
                    clickCount=if(gestures.isSecondTap(event.eventTime,event.x,event.y))2 else 1
                    if(relative)texture.postDelayed(longPress,android.view.ViewConfiguration.getLongPressTimeout().toLong())
                    if(!relative){pointer.move(event.x,event.y,view.width,view.height);pressed=true;sendPointer(1)}
                }
                MotionEvent.ACTION_POINTER_DOWN->{
                    releasePointer();moved=true
                    if(event.pointerCount==2){scrolling=true;gestures.scrollBegin((event.getX(0)+event.getX(1))/2f,(event.getY(0)+event.getY(1))/2f)}else scrolling=false
                }
                MotionEvent.ACTION_MOVE->{
                    if(event.pointerCount>=2){
                        if(scrolling&&event.pointerCount==2)sendTwoFingerScroll(event,view)
                        else {releasePointer();scrolling=false}
                        return@setOnTouchListener true
                    }
                    if(kotlin.math.abs(event.x-downX)>touchSlop||kotlin.math.abs(event.y-downY)>touchSlop)moved=true
                    if(relative)pointer.moveRelative(event.x-touchX,event.y-touchY,view.width,view.height) else pointer.move(event.x,event.y,view.width,view.height)
                    touchX=event.x;touchY=event.y
                    // 指针模式的纯移动使用显式远端指针移动事件(5):被控端无条件跟随,不受被动悬停抑制。
                    sendPointer(if(pressed)3 else if(relative)5 else 0)
                }
                MotionEvent.ACTION_UP->{
                    val quickTap=!moved&&event.eventTime-downAt<500
                    if(quickTap)gestures.recordTapUp(event.eventTime,event.x,event.y)
                    if(relative&&!pressed&&quickTap)pointerAction("left_click",clickCount)
                    releasePointer()
                }
                MotionEvent.ACTION_POINTER_UP->{scrolling=false;moved=true}
                MotionEvent.ACTION_CANCEL->{scrolling=false;releasePointer()}
                else->return@setOnTouchListener true
            }
            cursor.invalidate();true
        }
        texture.setOnHoverListener {view,event->
            if(event.actionMasked!=MotionEvent.ACTION_HOVER_MOVE||!pointer.move(event.x,event.y,view.width,view.height))return@setOnHoverListener false
            cursor.invalidate()
            OpenUUNativeBridge.nativeSendMouseEvent(handle,windowId,pointer.remoteX,pointer.remoteY,0,0,1,0)
            true
        }
    }
    /** 切换模式或窗口失去焦点时先释放鼠标，避免远端一直处于拖拽状态。 */
    fun releasePointer(){texture.removeCallbacks(longPress);touching=false;moved=true;if(pressed){pressed=false;sendPointer(2)}}
    /** 统一使用当前逻辑坐标发送事件。 */
    private fun sendPointer(kind:Int){OpenUUNativeBridge.nativeSendMouseEvent(handle,windowId,pointer.remoteX,pointer.remoteY,kind,0,clickCount,0)}
    /** 双指滚动:以 centroid 位移驱动滚轮,不足一格的余量由状态机保留累计。 */
    private fun sendTwoFingerScroll(event:MotionEvent,view:android.view.View){
        val x=(event.getX(0)+event.getX(1))/2f
        val y=(event.getY(0)+event.getY(1))/2f
        pointer.move(x,y,view.width,view.height)
        val (dx,dy)=gestures.scrollAccumulate(x,y)
        if(dx!=0f||dy!=0f)OpenUUNativeBridge.nativeSendScrollEvent(handle,windowId,pointer.remoteX,pointer.remoteY,dx,dy,true,0)
    }
    /** 原生设置只接受已校验模式，光标开关不改变输入坐标。 */
    fun configure(settings:JSONObject){releasePointer();relative=settings.optString("input_mode")=="pointer";cursorVisible=settings.optBoolean("cursor",true);cursor.visibility=if(cursorVisible)android.view.View.VISIBLE else android.view.View.INVISIBLE}
    /** 被控端光标归一化位置更新;键盘平移模式下让光标附近区域保持可见。 */
    fun cursorPos(x:Float,y:Float){
        if(!y.isFinite())return
        cursorYNorm=y.coerceIn(0f,1f)
        if(keyboardPan)applyPan()
    }

    /** 键盘开合切换平移模式;关闭时恢复整屏适配布局。 */
    fun setKeyboardPan(enabled:Boolean){
        if(keyboardPan==enabled)return
        keyboardPan=enabled
        if(enabled)applyPan()else{texture.translationY=0f;fit()}
    }

    /** 平移模式:纹理按视口宽度等比放大,纵向随远程光标平移并夹紧在可视范围内。 */
    private fun applyPan(){
        if(container.width<=0||container.height<=0||aspect<=0f)return
        val width=container.width
        val height=(width/aspect).toInt().coerceAtLeast(1)
        if(texture.layoutParams?.width!=width||texture.layoutParams?.height!=height){
            texture.layoutParams=FrameLayout.LayoutParams(width,height,android.view.Gravity.TOP or android.view.Gravity.CENTER_HORIZONTAL)
            cursor.layoutParams=FrameLayout.LayoutParams(width,height,android.view.Gravity.TOP or android.view.Gravity.CENTER_HORIZONTAL)
        }
        val offset=RemoteViewportPan.offsetY(height.toFloat(),container.height.toFloat(),cursorYNorm)
        texture.translationY=offset
        cursor.translationY=offset
        cursor.invalidate()
    }

    /** 纹理和光标共享相同的有效视频区域，黑边不参与输入坐标计算。 */
    private fun fit() {
        if(container.width<=0||container.height<=0)return
        val width=minOf(container.width,(container.height*aspect).toInt()).coerceAtLeast(1)
        val height=(width/aspect).toInt().coerceAtLeast(1)
        if(texture.layoutParams?.width!=width||texture.layoutParams?.height!=height) {
            texture.layoutParams=FrameLayout.LayoutParams(width,height,android.view.Gravity.CENTER)
            cursor.layoutParams=FrameLayout.LayoutParams(width,height,android.view.Gravity.CENTER)
        }
    }
    /** 将主线程收到的远端光标形状应用到当前覆盖层。 */
    fun cursorKind(kind:String){cursor.setKind(kind)}
    /** 工具栏只提供固定按钮和滚轮操作，始终使用当前原生光标的远端位置。 */
    fun pointerAction(operation:String,clickCount:Int=1) {
        check(!released&&hasFrame){"请等待远端画面就绪"}
        when(operation) {
            "left_click","right_click"->{
                val button=if(operation=="right_click")1 else 0
                val down=OpenUUNativeBridge.nativeSendMouseEvent(handle,windowId,pointer.remoteX,pointer.remoteY,1,button,clickCount,0)
                val up=OpenUUNativeBridge.nativeSendMouseEvent(handle,windowId,pointer.remoteX,pointer.remoteY,2,button,clickCount,0)
                check(down==0&&up==0){"鼠标指令发送失败"}
            }
            "scroll_up","scroll_down"->check(OpenUUNativeBridge.nativeSendScrollEvent(handle,windowId,pointer.remoteX,pointer.remoteY,0f,if(operation=="scroll_up")120f else -120f,true,0)==0){"滚轮指令发送失败"}
            else->error("不支持的鼠标操作")
        }
    }
    /** 使用原生内容视口布局，Rune 客户端无需创建 WebView 才能显示画面。 */
    fun layout(rect:JSONObject) {
        check(!released)
        val values=listOf("x","y","width","height").map{rect.getDouble(it)}
        require(values.all{it.isFinite()&&it in 0.0..1.0}&&values[2]>0&&values[3]>0&&values[0]+values[2]<=1.000001&&values[1]+values[3]<=1.000001)
        val root=activity.findViewById<FrameLayout>(android.R.id.content)
        val view=viewport?:root.also{viewport=it;it.addOnLayoutChangeListener(viewportChanged)}
        require(view.width>0&&view.height>0){"原生内容视口尚未布局"}
        val origin=IntArray(2);val parentOrigin=IntArray(2)
        view.getLocationInWindow(origin);root.getLocationInWindow(parentOrigin)
        lastRect=JSONObject(rect.toString())
        if(container.parent==null)root.addView(container)
        container.layoutParams=FrameLayout.LayoutParams((view.width*values[2]).toInt().coerceAtLeast(1),(view.height*values[3]).toInt().coerceAtLeast(1)).apply{
            leftMargin=origin[0]-parentOrigin[0]+(view.width*values[0]).toInt()
            topMargin=origin[1]-parentOrigin[1]+(view.height*values[1]).toInt()
        }
    }
    fun video(codec:Int,flags:Int,timestamp:Long,width:Int,height:Int,data:ByteArray){decoder.submitFrame(codec,flags,timestamp,width,height,data)}
    fun release(){if(released)return;releasePointer();released=true;viewport?.removeOnLayoutChangeListener(viewportChanged);viewport=null;lastRect=null;texture.setOnTouchListener(null);texture.setOnHoverListener(null);decoder.release();output?.release();output=null;(container.parent as? android.view.ViewGroup)?.removeView(container)}
    override fun onSurfaceTextureAvailable(value:SurfaceTexture,width:Int,height:Int){output=Surface(value);decoder.attachSurface(output!!)}
    override fun onSurfaceTextureSizeChanged(value:SurfaceTexture,width:Int,height:Int){}
    override fun onSurfaceTextureUpdated(value:SurfaceTexture){}
    override fun onSurfaceTextureDestroyed(value:SurfaceTexture):Boolean{decoder.attachSurface(null);output?.release();output=null;return true}
}
