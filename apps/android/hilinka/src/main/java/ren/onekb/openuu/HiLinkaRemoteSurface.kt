package ren.onekb.openuu

import android.app.Activity
import android.graphics.Color
import android.graphics.SurfaceTexture
import android.view.MotionEvent
import android.view.Surface
import android.view.TextureView
import android.widget.FrameLayout
import org.json.JSONObject

/** 解码与输入均留在原生层，HTML 只提供工具栏和相对布局。 */
class HiLinkaRemoteSurface(private val activity:Activity,private val handle:Long,private val windowId:Int) : TextureView.SurfaceTextureListener {
    val container=FrameLayout(activity).apply {setBackgroundColor(Color.BLACK)}
    private val texture=TextureView(activity)
    private val pointer=HiLinkaRemotePointer()
    private val cursor=HiLinkaRemoteCursor(activity,pointer)
    private var relative=false
    private var cursorVisible=true
    private var pressed=false
    private var touchX=0f
    private var touchY=0f
    private var downX=0f
    private var downY=0f
    private var downAt=0L
    private var moved=false
    private var touching=false
    private val longPress=Runnable {if(relative&&touching&&!moved&&!released){pressed=true;sendPointer(1)}}
    private val touchSlop=android.view.ViewConfiguration.get(activity).scaledTouchSlop
    private var aspect=1f
    private var output:Surface?=null
    private var released=false
    private var hasFrame=false
    private var lastRect:JSONObject?=null
    private var viewport:android.webkit.WebView?=null
    private val viewportChanged=android.view.View.OnLayoutChangeListener {_,_,_,_,_,_,_,_,_->lastRect?.let{layout(it)}}
    private val decoder=VideoDecoderSurface(onTelemetry={stats->activity.runOnUiThread {
        if(released)return@runOnUiThread
        pointer.reportedSize(stats.width,stats.height)
        hasFrame=true
        aspect=stats.actualWidth.coerceAtLeast(1).toFloat()/stats.actualHeight.coerceAtLeast(1)
        fit()
    }},onRequestKeyframe={OpenUUNativeBridge.nativeRequestKeyframe(handle,windowId)})
    init {
        texture.surfaceTextureListener=this
        container.addView(texture)
        container.addView(cursor)
        container.addOnLayoutChangeListener {_,_,_,_,_,_,_,_,_->releasePointer();fit()}
        texture.setOnTouchListener {view,event->
            if(released||!hasFrame)return@setOnTouchListener false
            when(event.actionMasked) {
                MotionEvent.ACTION_DOWN->{
                    touchX=event.x;touchY=event.y;downX=touchX;downY=touchY;downAt=event.eventTime;moved=false;touching=true
                    if(relative)texture.postDelayed(longPress,android.view.ViewConfiguration.getLongPressTimeout().toLong())
                    if(!relative){pointer.move(event.x,event.y,view.width,view.height);pressed=true;sendPointer(1)}
                }
                MotionEvent.ACTION_POINTER_DOWN->{releasePointer();moved=true}
                MotionEvent.ACTION_MOVE->{
                    if(event.pointerCount!=1){releasePointer();return@setOnTouchListener true}
                    if(kotlin.math.abs(event.x-downX)>touchSlop||kotlin.math.abs(event.y-downY)>touchSlop)moved=true
                    if(relative)pointer.moveRelative(event.x-touchX,event.y-touchY,view.width,view.height) else pointer.move(event.x,event.y,view.width,view.height)
                    touchX=event.x;touchY=event.y
                    sendPointer(if(pressed)3 else 0)
                }
                MotionEvent.ACTION_UP->{
                    if(relative&&!pressed&&!moved&&event.eventTime-downAt<500)pointerAction("left_click")
                    releasePointer()
                }
                MotionEvent.ACTION_CANCEL->releasePointer()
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
    private fun sendPointer(kind:Int){OpenUUNativeBridge.nativeSendMouseEvent(handle,windowId,pointer.remoteX,pointer.remoteY,kind,0,1,0)}
    /** 原生设置只接受已校验模式，光标开关不改变输入坐标。 */
    fun configure(settings:JSONObject){releasePointer();relative=settings.optString("input_mode")=="pointer";cursorVisible=settings.optBoolean("cursor",true);cursor.visibility=if(cursorVisible)android.view.View.VISIBLE else android.view.View.INVISIBLE}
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
    fun pointerAction(operation:String) {
        check(!released&&hasFrame){"请等待远端画面就绪"}
        when(operation) {
            "left_click","right_click"->{
                val button=if(operation=="right_click")1 else 0
                val down=OpenUUNativeBridge.nativeSendMouseEvent(handle,windowId,pointer.remoteX,pointer.remoteY,1,button,1,0)
                val up=OpenUUNativeBridge.nativeSendMouseEvent(handle,windowId,pointer.remoteX,pointer.remoteY,2,button,1,0)
                check(down==0&&up==0){"鼠标指令发送失败"}
            }
            "scroll_up","scroll_down"->check(OpenUUNativeBridge.nativeSendScrollEvent(handle,windowId,pointer.remoteX,pointer.remoteY,0f,if(operation=="scroll_up")120f else -120f,true,0)==0){"滚轮指令发送失败"}
            else->error("不支持的鼠标操作")
        }
    }
    fun layout(rect:JSONObject) {
        check(!released)
        val values=listOf("x","y","width","height").map{rect.getDouble(it)}
        require(values.all{it.isFinite()&&it in 0.0..1.0}&&values[2]>0&&values[3]>0&&values[0]+values[2]<=1.000001&&values[1]+values[3]<=1.000001)
        val root=activity.findViewById<FrameLayout>(android.R.id.content)
        val web=viewport?:findWebView(root)?.also{viewport=it;it.addOnLayoutChangeListener(viewportChanged)}
            ?:error("Tauri WebView 尚未就绪")
        require(web.width>0&&web.height>0){"Tauri 视口尚未布局"}
        val origin=IntArray(2);val parentOrigin=IntArray(2)
        web.getLocationInWindow(origin);root.getLocationInWindow(parentOrigin)
        lastRect=JSONObject(rect.toString())
        if(container.parent==null)root.addView(container)
        container.layoutParams=FrameLayout.LayoutParams((web.width*values[2]).toInt().coerceAtLeast(1),(web.height*values[3]).toInt().coerceAtLeast(1)).apply{
            leftMargin=origin[0]-parentOrigin[0]+(web.width*values[0]).toInt()
            topMargin=origin[1]-parentOrigin[1]+(web.height*values[1]).toInt()
        }
    }
    private fun findWebView(view:android.view.View):android.webkit.WebView? {
        if(view is android.webkit.WebView)return view
        if(view is android.view.ViewGroup)for(index in 0 until view.childCount)findWebView(view.getChildAt(index))?.let{return it}
        return null
    }
    fun video(codec:Int,flags:Int,timestamp:Long,width:Int,height:Int,data:ByteArray){decoder.submitFrame(codec,flags,timestamp,width,height,data)}
    fun release(){if(released)return;releasePointer();released=true;viewport?.removeOnLayoutChangeListener(viewportChanged);viewport=null;lastRect=null;texture.setOnTouchListener(null);texture.setOnHoverListener(null);decoder.release();output?.release();output=null;(container.parent as? android.view.ViewGroup)?.removeView(container)}
    override fun onSurfaceTextureAvailable(value:SurfaceTexture,width:Int,height:Int){output=Surface(value);decoder.attachSurface(output!!)}
    override fun onSurfaceTextureSizeChanged(value:SurfaceTexture,width:Int,height:Int){}
    override fun onSurfaceTextureUpdated(value:SurfaceTexture){}
    override fun onSurfaceTextureDestroyed(value:SurfaceTexture):Boolean{decoder.attachSurface(null);output?.release();output=null;return true}
}
