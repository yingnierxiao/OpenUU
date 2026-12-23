package ren.onekb.openuu

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.DisplayMetrics
import android.view.WindowManager

/** 屏幕采集使用系统授权和可见前台通知，每次启动重新获取授权。 */
class HiLinkaRemoteCaptureService:Service() {
    companion object {@Volatile var active:HiLinkaRemoteCaptureService?=null;private set}
    private var projection:MediaProjection?=null
    private var display:VirtualDisplay?=null
    private var encoder:ScreenCaptureEncoder?=null
    private var encoderSurface:android.view.Surface?=null
    private var owner:HiLinkaRemoteSession?=null
    override fun onBind(intent:Intent?):IBinder?=null
    override fun onStartCommand(intent:Intent?,flags:Int,startId:Int):Int {
        try {
            val session=HiLinkaRemoteSession.active ?: error("远控授权已失效")
            owner=session
            check(projection==null){"屏幕共享已启动"}
            val manager=getSystemService(NotificationManager::class.java)
            if(Build.VERSION.SDK_INT>=26)manager.createNotificationChannel(NotificationChannel("hilinka-remote","HiLinka 屏幕共享",NotificationManager.IMPORTANCE_LOW))
            val builder=if(Build.VERSION.SDK_INT>=26)Notification.Builder(this,"hilinka-remote")else Notification.Builder(this)
            val notice=builder.setContentTitle("HiLinka 正在共享屏幕").setSmallIcon(android.R.drawable.ic_menu_view).setOngoing(true).build()
            if(Build.VERSION.SDK_INT>=29)startForeground(4301,notice,ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)else startForeground(4301,notice)
            @Suppress("DEPRECATION") val data=intent?.getParcelableExtra<Intent>("projection")?:error("缺少屏幕共享授权")
            projection=(getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager).getMediaProjection(intent.getIntExtra("result",0),data)
            projection!!.registerCallback(object:MediaProjection.Callback(){override fun onStop(){stopSelf()}},Handler(Looper.getMainLooper()))
            val metrics=DisplayMetrics();@Suppress("DEPRECATION") (getSystemService(Context.WINDOW_SERVICE) as WindowManager).defaultDisplay.getRealMetrics(metrics)
            val (width,height)=ScreenCaptureEncoder.computeAlignedEncodeSize(metrics.widthPixels,metrics.heightPixels,1920)
            encoder=ScreenCaptureEncoder(width,height,metrics.widthPixels,metrics.heightPixels,30,4_000_000,false,onEncodedPacket={codec,packetFlags,ts,w,h,bytes->session.sendFrame(codec,packetFlags,ts,w,h,bytes)})
            encoderSurface=encoder!!.start()?:error("H.264 编码器不可用");display=projection!!.createVirtualDisplay("HiLinka remote",width,height,metrics.densityDpi,DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,null,null,null)
            active=this;session.startHost()
        }catch(error:Throwable){android.util.Log.e("HiLinkaRemote","screen capture could not start",error);owner?.captureFailed("屏幕共享启动失败："+(error.message?:"未知错误"));stopSelf()}
        return START_NOT_STICKY
    }
    fun setStreaming(enabled:Boolean){display?.surface=if(enabled)encoderSurface else null;if(enabled)requestKeyframe()}
    fun requestKeyframe(){encoder?.requestKeyframe()}
    override fun onDestroy(){owner?.captureStopped();owner=null;if(active===this)active=null;display?.release();display=null;encoder?.stop();encoder=null;encoderSurface=null;projection?.stop();projection=null;super.onDestroy()}
}
