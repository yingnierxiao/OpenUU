package ren.onekb.openuu

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID

/** 只接收 HiLinka 控制面授权，不启动 OpenUU 公网发现、独立账号或配对界面。 */
class HiLinkaRemoteSession(private val activity:Activity,directory:String,name:String):NativeCallbackListener {
    companion object {
        const val PROJECTION_REQUEST=4301
        const val DESKTOP=0x7fffff00
        const val BUNDLE="__openuu_full_desktop__"
        @Volatile var active:HiLinkaRemoteSession?=null; private set
        @JvmStatic fun isHostAuthorized()=active?.let{it.hostRunning&&it.expires>System.currentTimeMillis()/1000}==true
        @JvmStatic fun projectionResult(activity:Activity,request:Int,result:Int,data:Intent?):Boolean {
            if(request==HiLinkaRemoteFiles.UPLOAD_REQUEST||request==HiLinkaRemoteFiles.DOWNLOAD_REQUEST)return active?.files?.result(request,result,data)?:true
            if(request!=PROJECTION_REQUEST)return false
            val session=active ?: return true
            session.pending=false
            if(!session.profile.optBoolean("host_enabled")||session.expires<=System.currentTimeMillis()/1000||session.destroyed)return true
            if(result!=Activity.RESULT_OK||data==null){session.error="屏幕共享授权已取消";return true}
            val intent=Intent(activity,HiLinkaRemoteCaptureService::class.java).putExtra("result",result).putExtra("projection",data)
            if(Build.VERSION.SDK_INT>=26)activity.startForegroundService(intent) else activity.startService(intent)
            return true
        }
    }
    private val main=Handler(Looper.getMainLooper())
    private var host=0L
    private val lifecycle=RemoteSessionLifecycle()
    private var viewer:Long
        get()=lifecycle.viewer
        set(value){lifecycle.viewer=value}
    private var profile=JSONObject()
    private var expires:Long
        get()=lifecycle.leaseExpires
        set(value){lifecycle.leaseExpires=value}
    private var binding=""
    private var target=""
    private var peerPlatform=""
    private var sessionId=""
    private var connected=false
    @Volatile private var hostRunning=false
    @Volatile private var subscribed=false
    private var destroyed=false
    private var pending=false
    private var port=39481
    private var accessCode=""
    private var error=""
    private var status=""
    private var frames=0L
    private var cursorKind="arrow"
    private var apps=JSONArray()
    private val windows=linkedMapOf<Int,JSONObject>()
    private val closed=HashSet<Int>()
    private val surfaces=linkedMapOf<Int,HiLinkaRemoteSurface>()
    private val vault=HiLinkaRemoteCredentialVault(activity)
    private var keyboard:HiLinkaRemoteKeyboard?=null
    private var viewerSettings:HiLinkaViewerSettings?=null
    private var desktop=JSONObject()
    private var files:HiLinkaRemoteFiles?=null
    private var pendingFiles=false
    private var fileRequest=""
    private var fileDeadline=0L
    private val hardware=HiLinkaRemoteHardware {code,down,repeat,mods->
        val id=surfaces.keys.lastOrNull()
        if(connected&&viewer!=0L&&id!=null)OpenUUNativeBridge.nativeSendKeyEvent(viewer,id,code,down,repeat,mods)
    }
    private val localControls=HiLinkaRemoteLocalControls(activity)
    private val powerConfirmation=HiLinkaRemoteSystemConfirmation(activity)
    @Volatile private var audioPlayer:AudioStreamPlayer?=null
    @Volatile private var audioEnabled=false
    private var peerScope=""
    private var pendingUnlock=""
    private var promptedForLock=false
    private val clipboard=HiLinkaRemoteClipboard(activity,{connected&&desktop.optBoolean("clipboard")&&desktop.has("locked")&&!desktop.optBoolean("locked")},{text->sendDesktop(JSONObject().put("action","clipboard_push").put("text",text))},{message->status=message})
    private val folder=directory
    private val deviceName=name
    @Volatile private var generation=0L
    @Volatile private var frameGate=HiLinkaRemoteFrameGate()
    private val requestScheduled=java.util.concurrent.atomic.AtomicBoolean(false)
    private val keyframeRequests=HashMap<Int,Long>()
    private val tick=object:Runnable {override fun run(){if(lifecycle.shouldInvalidate(System.currentTimeMillis()/1000))invalidate();if(pendingFiles&&android.os.SystemClock.elapsedRealtime()>=fileDeadline){runCatching{revokeFiles()}.onFailure{status="文件授权撤销失败，连接已关闭"};if(connected)status="文件访问授权超时，请重试"};main.postDelayed(this,1000)}}
    init {
        HiLinkaRemoteDiagnostics.install(activity.applicationContext)
        File(directory).mkdirs()
        check(OpenUUNativeBridge.nativeInitAndroidContext(activity.applicationContext)==0)
        host=OpenUUNativeBridge.nativeCreateMeshRuntime(directory,name,this)
        check(host!=0L){"无法初始化私网远控"}
        active=this;main.postDelayed(tick,1000)
    }
    fun action(request:JSONObject):JSONObject {
        check(!destroyed){"远控组件已销毁"}
        if(expires<=System.currentTimeMillis()/1000)invalidate()
        when(request.getString("action")) {
            "identity"->return JSONObject(OpenUUNativeBridge.nativeMeshIdentity(host))
            "configure"->{
                val next=request.getJSONObject("profile");val expiry=next.optLong("lease_expires_at")
                if(expiry<=System.currentTimeMillis()/1000){invalidate();error("私网授权已到期")}
                val address=next.optString("local_ip")+"|"+next.optString("network")
                if(binding.isNotEmpty()&&address!=binding)invalidate()
                if(OpenUUNativeBridge.nativeConfigureMesh(host,next.toString())!=0){invalidate();error("无效私网授权")}
                if(viewer!=0L&&OpenUUNativeBridge.nativeConfigureMesh(viewer,next.toString())!=0){invalidate();error("远控授权已撤销")}
                if(viewer!=0L&&peerScope.isNotEmpty()){
                    val peers=next.optJSONArray("peers")?:JSONArray()
                    val scope=HiLinkaRemotePeerIdentity.scope(folder,peers,target)
                    if(scope!=peerScope)disconnectViewer("配对身份已变更或设备已移除")
                }
                profile=next;expires=expiry;binding=address
                if(!next.optBoolean("host_enabled"))stopHost()
            }
            "host"->{
                if(!request.optBoolean("enabled"))stopHost() else {
                    check(profile.optBoolean("host_enabled")&&expires>System.currentTimeMillis()/1000){"缺少被控授权"}
                    if(HiLinkaRemoteInputService.active==null){activity.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS));error("请在辅助功能中启用 HiLinka 远程输入，再允许控制")}
                    port=request.getInt("port");accessCode=request.getString("access_code")
                    if(!hostRunning&&!pending){pending=true;activity.startActivityForResult((activity.getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager).createScreenCaptureIntent(),PROJECTION_REQUEST)}
                }
            }
            "connect"->{
                HiLinkaRemoteDiagnostics.event("connect.requested")
                check(expires>System.currentTimeMillis()/1000){"私网授权已到期"}
                disconnectViewer("开始新的出站会话")
                viewer=OpenUUNativeBridge.nativeCreateMeshRuntime(folder,deviceName,HiLinkaRemoteViewerListener(this,generation))
                check(viewer!=0L&&OpenUUNativeBridge.nativeConfigureMesh(viewer,profile.toString())==0){"私网主控初始化失败"}
                target=request.getString("target");peerPlatform=request.optString("platform");sessionId=UUID.randomUUID().toString();frames=0;error=""
                peerScope=HiLinkaRemotePeerIdentity.scope(folder,profile.getJSONArray("peers"),target)?:error("目标设备尚未配对或身份不唯一")
                viewerSettings=HiLinkaViewerSettings(activity,peerScope)
                check(OpenUUNativeBridge.nativeConnectSmart(viewer,target,request.getInt("port"),request.getString("access_code"))==0){"远控连接失败"}
            }
            "disconnect"->disconnectViewer("主控主动断开")
            "keyboard","input_key"->{
                checkSession(request);check(viewerSettings?.snapshot()?.optBoolean("view_only")!=true){"仅观看模式不能发送键盘输入"};val id=request.getInt("window_id")
                check(windows.containsKey(id)&&surfaces.containsKey(id)){"远端画面尚未就绪"}
                val token=generation;val boundSession=sessionId
                val valid={viewerSettings?.snapshot()?.optBoolean("view_only")!=true&&connected&&!destroyed&&generation==token&&sessionId==boundSession&&expires>System.currentTimeMillis()/1000&&windows.containsKey(id)&&surfaces.containsKey(id)}
                if(request.getString("action")=="keyboard"){
                    keyboard?.release();keyboard=null
                    if(request.optBoolean("enabled")){
                        HiLinkaRemoteDiagnostics.event("keyboard.open")
                        // 句柄在创建时冻结:会话清理认领清零后,抬起与文本提交仍发向原句柄
                        val sends=HiLinkaKeyboardSends(viewer,id,
                            {handle,window,text->OpenUUNativeBridge.nativeSendTextCommit(handle,window,text)==0},
                            {handle,window,code,down,repeat,mods->OpenUUNativeBridge.nativeSendKeyEvent(handle,window,code,down,repeat,mods)==0},
                            {status="远端按键发送失败"},
                            {status="远端文字发送失败";keyboard?.hide()})
                        keyboard=HiLinkaRemoteKeyboard(activity,peerPlatform=="macos",valid,sends.textCommit,sends.keyEvent).also{it.show()}
                    }
                    // 键盘开合切换远控画面平移模式,纹理随被控端光标避开键盘遮挡。
                    val panEnabled=request.optBoolean("enabled")
                    for(surface in surfaces.values)surface.setKeyboardPan(panEnabled)
                }else{
                    val key=request.getString("key")
                    val code=HiLinkaRemoteKeys.named(key)?:error("不支持的远端按键")
                    val mods=request.optInt("modifiers");require(mods in 0..15)
                    if(valid()){
                        OpenUUNativeBridge.nativeSendKeyEvent(viewer,id,code,true,false,mods)
                        OpenUUNativeBridge.nativeSendKeyEvent(viewer,id,code,false,false,mods)
                    }
                }
            }
            "close_window","start_app","input_text"->{
                checkSession(request);val id=request.getInt("window_id")
                when(request.getString("action")) {
                    "close_window"->{keyboard?.release();keyboard=null;vault.cancel();pendingUnlock="";if(id==DESKTOP){sendDesktop(JSONObject().put("action","end"));clipboard.enable(false)};closed.add(id);surfaces.remove(id)?.release();windows.remove(id);OpenUUNativeBridge.nativeStopRemoteSession(viewer,id)}
                    "start_app"->{
                        val bundle=request.getString("bundle_id")
                        check(bundle==BUNDLE||(0 until apps.length()).any{apps.optJSONObject(it)?.optString("bundle_id")==bundle}){"无效远端应用"}
                        closed.clear();OpenUUNativeBridge.nativeStartRemoteSession(viewer,bundle,0)
                    }
                    "input_text"->{check(viewerSettings?.snapshot()?.optBoolean("view_only")!=true){"仅观看模式不能输入"};val text=request.getString("text");require(text.length<=4096);OpenUUNativeBridge.nativeSendTextCommit(viewer,id,text)}
                }
            }
            "viewer_settings"->{checkSession(request);applyViewerSettings(request.getJSONObject("settings"))}
            "local_control"->{
                checkSession(request)
                val token=generation;val bound=sessionId
                val valid={connected&&!destroyed&&generation==token&&sessionId==bound&&expires>System.currentTimeMillis()/1000}
                when(request.getString("operation")){
                    "rotate"->localControls.rotate()
                    "pip"->{vault.cancel();pendingUnlock="";keyboard?.hide();localControls.pip()}
                    "files"->{
                        check(viewerSettings?.snapshot()?.optBoolean("view_only")!=true){"仅观看模式不能传输文件"}
                        check(desktop.optBoolean("files_supported")){"请先更新被控端文件组件"}
                        check(!pendingFiles){"正在等待文件访问授权"};pendingFiles=true;fileRequest=UUID.randomUUID().toString();fileDeadline=android.os.SystemClock.elapsedRealtime()+10000
                        try{sendDesktop(JSONObject().put("action","file_access").put("enabled",true).put("request_id",fileRequest))}catch(e:Exception){pendingFiles=false;fileRequest="";throw e}
                    }
                    "display"->{
                        check(desktop.optBoolean("display_supported")){"被控端需要更新显示器选择组件"}
                        val displays=desktop.optJSONArray("displays")?:JSONArray()
                        val choices=(0 until displays.length()).map{displays.getJSONObject(it)}
                        android.app.AlertDialog.Builder(activity).setTitle("选择远端显示器").setItems(choices.map{it.optString("name")+"  "+it.optInt("width")+"×"+it.optInt("height")}.toTypedArray()){_,which->
                            if(valid()&&which in choices.indices)sendDesktop(JSONObject().put("action","select_display").put("display_id",choices[which].getString("id")))
                        }.setNegativeButton("取消",null).show()
                    }
                    "bitrate"->localControls.bitrate(viewerSettings!!.snapshot().getInt("bitrate"),valid,::applyViewerSettings)
                    "keyboard","mouse","gamepad"->localControls.showPeripherals(request.getString("operation"))
                    else->error("未知本机操作")
                }
            }
            "system_operation"->{
                checkSession(request);check(viewerSettings?.snapshot()?.optBoolean("view_only")!=true){"仅观看模式不能控制系统"}
                val operation=request.getString("operation");require(operation in setOf("restart","shutdown","task_manager"))
                check((operation=="task_manager"&&peerPlatform=="windows")||desktop.optBoolean("system_supported")){"被控端需要更新系统操作组件"}
                val token=generation;val bound=sessionId
                val valid={connected&&generation==token&&sessionId==bound&&expires>System.currentTimeMillis()/1000&&viewerSettings?.snapshot()?.optBoolean("view_only")!=true}
                if(operation=="task_manager") {
                    check(desktop.has("locked")&&!desktop.optBoolean("locked")){"请先解锁远端电脑"}
                    if(peerPlatform=="windows"){
                        val id=request.optInt("window_id",DESKTOP)
                        check(surfaces.containsKey(id)){"请先打开远端桌面"}
                        OpenUUNativeBridge.nativeSendKeyEvent(viewer,id,53,true,false,3)
                        OpenUUNativeBridge.nativeSendKeyEvent(viewer,id,53,false,false,3)
                    }else sendDesktop(JSONObject().put("action",operation))
                }
                else powerConfirmation.show(operation,valid){sendDesktop(JSONObject().put("action",operation))}
            }
            "desktop_control"->{checkSession(request);desktopAction(request.getString("operation"),request.optBoolean("enabled"))}
            "status"->{}
            else->error("不支持的原生远控操作")
        }
        return snapshot()
    }
    fun surface(request:JSONObject):JSONObject {
        checkSession(request);val id=request.getInt("window_id")
        when(request.getString("action")) {
            "detach"->{keyboard?.release();keyboard=null;surfaces.remove(id)?.release()}
            "focus"->{if(!request.optBoolean("focused"))for(surface in surfaces.values)surface.releasePointer()}
            "pointer"->(surfaces[id]?:error("远端画面尚未挂载")).pointerAction(request.getString("operation"))
            "attach","resize"->{check(windows.containsKey(id)){"远端窗口已关闭"};surfaces.getOrPut(id){HiLinkaRemoteSurface(activity,viewer,id).also{it.cursorKind(cursorKind);viewerSettings?.snapshot()?.let(it::configure)}}.layout(request);OpenUUNativeBridge.nativeRequestKeyframe(viewer,id)}
            else->error("不支持的画面操作")
        }
        maybeAutoUnlock()
        return JSONObject().put("attached",surfaces.containsKey(id))
    }
    /** 网页只能读取安全状态白名单，挑战、用户标识和剪贴板正文只留在原生。 */
    private fun publicDesktop()=JSONObject().apply {
        for(key in arrayOf("files_supported","files_enabled","displays","display_supported","selected_display","system_supported","restore_sound","restore_sound_supported","locked","unlock_supported","unlock_state","clipboard_supported","privacy_supported","mute_supported","lock_supported","privacy","mute","lock_on_exit","clipboard","message"))if(desktop.has(key))put(key,desktop.get(key))
        put("credential_saved",desktop.optString("user").isNotEmpty()&&vault.saved(peerScope+"|"+desktop.optString("user")))
    }
    /** 画质通过已有可靠控制协议生效，解码仍固定 H.264。 */
    private fun sendQuality(){val settings=viewerSettings?.snapshot()?:return;val bitrate=if(settings.optBoolean("custom_bitrate"))settings.getInt("bitrate")else if(settings.getInt("quality")==1)10000 else 6000;check(OpenUUNativeBridge.nativeSendStreamQuality(viewer,settings.getInt("quality"),settings.getInt("resolution"),settings.getInt("fps"),bitrate,false,true)==0){"画质设置发送失败"}}
    /** 取消本地在途传输与远端策略分别处理；仅观看时不能遗留文件访问授权。 */
    private fun revokeFiles(){
        val revoke=pendingFiles||files!=null||desktop.optBoolean("files_enabled")
        files?.close();files=null;pendingFiles=false;fileRequest="";fileDeadline=0
        if(revoke&&connected&&viewer!=0L&&expires>System.currentTimeMillis()/1000)
            try{sendDesktop(JSONObject().put("action","file_access").put("enabled",false).put("request_id",UUID.randomUUID().toString()))}catch(e:Exception){disconnectViewer("文件访问撤销失败");error="文件访问撤销失败，连接已关闭"}
    }
    private fun applyViewerSettings(input:JSONObject){
        val value=viewerSettings!!.apply(input)
        if(value.optBoolean("view_only")){revokeFiles();hardware.release();keyboard?.release();keyboard=null;vault.cancel();powerConfirmation.close()}
        for(surface in surfaces.values)surface.configure(value)
        if(input.has("key_mapping")&&!value.optBoolean("key_mapping"))hardware.release()
        if(input.has("auto_unlock")&&!value.optBoolean("auto_unlock")){vault.cancel();pendingUnlock=""}
        if(input.has("audio")){
            val enabled=value.optBoolean("audio");audioEnabled=enabled
            if(enabled&&audioPlayer==null)audioPlayer=AudioStreamPlayer()
            audioPlayer?.setMuted(!enabled)
            check(OpenUUNativeBridge.nativeSendAudioControl(viewer,enabled,false)==0){"声音设置发送失败"}
        }
        if(input.keys().asSequence().any{it in setOf("quality","fps","resolution","bitrate","custom_bitrate")})sendQuality()
    }
    fun dispatchKeyEvent(event:android.view.KeyEvent):Boolean {
        if(!connected||!activity.hasWindowFocus()||keyboard?.ready()==true)return false
        val settings=viewerSettings?.snapshot()?:return false
        return hardware.key(event,settings.optBoolean("key_mapping")&&!settings.optBoolean("view_only")&&expires>System.currentTimeMillis()/1000)
    }
    fun onUserLeaveHint(){if(connected&&viewerSettings?.snapshot()?.optBoolean("auto_pip")==true&&localControls.pipSupported()){vault.cancel();pendingUnlock="";runCatching{localControls.pip()}.onFailure{status=it.message?:"进入小窗失败"}}}
    fun viewerAudio(token:Long,codec:Int,flags:Int,channels:Int,rate:Int,ts:Long,data:ByteArray){if(token==generation&&connected&&audioEnabled)audioPlayer?.submitFrame(codec,flags,channels,rate,ts,data)}
    /** 所有桌面消息固定发往当前已验证会话，秘密从不写入快照或日志。 */
    private fun sendDesktop(input:JSONObject){check(connected&&expires>System.currentTimeMillis()/1000){"远控授权已失效"};check(OpenUUNativeBridge.nativeSendDesktopCommand(viewer,input.toString())==0){"桌面指令发送失败"}}
    /** 只接受明确的原生操作名称，网页不得提交密码、目标或剪贴板正文。 */
    private fun desktopAction(operation:String,enabled:Boolean){
        check(viewerSettings?.snapshot()?.optBoolean("view_only")!=true||operation in setOf("status","forget_credential")){"仅观看模式不能控制桌面"}
        when(operation){
            "unlock"->{if(desktop.optString("unlock_state")=="submitted"){status="正在等待远端系统确认";return};promptedForLock=true;vault.cancel();pendingUnlock=UUID.randomUUID().toString();sendDesktop(JSONObject().put("action","status").put("request_id",pendingUnlock))}
            "forget_credential"->{vault.forget(peerScope+"|"+desktop.optString("user"));status="已删除本机保存的密码"}
            "clipboard_push"->clipboard.push()
            "status","lock","lock_on_exit","clipboard","clipboard_pull","mute","privacy","restore_sound"->sendDesktop(JSONObject().put("action",operation).put("enabled",enabled).put("request_id",UUID.randomUUID().toString()))
            else->error("不支持的桌面操作")
        }
    }
    /** 每次锁屏仅自动提示一次；用户取消后只允许主动点按钮重试，避免反复验证和锁定账号。 */
    private fun maybeAutoUnlock(){
        if(viewerSettings?.snapshot()?.optBoolean("auto_unlock",true)!=false&&viewerSettings?.snapshot()?.optBoolean("view_only")!=true&&!promptedForLock&&pendingUnlock.isEmpty()&&connected&&surfaces.isNotEmpty()&&activity.hasWindowFocus()&&desktop.optBoolean("locked")&&desktop.optBoolean("unlock_supported")){
            promptedForLock=true;desktopAction("unlock",false)
        }
    }
    /** 密码仅在系统认证回调中生成消息，发送前重新复核代际、用户、锁屏和挑战。 */
    private fun unlock(){
        if(!desktop.optBoolean("locked")||!desktop.optBoolean("unlock_supported")){status="远端未锁屏，或系统未开放安全密码输入";return}
        val challenge=desktop.optString("challenge");val user=desktop.optString("user");val token=generation;val id=sessionId
        if(challenge.isEmpty()||user.isEmpty())return
        val valid={token==generation&&id==sessionId&&connected&&expires>System.currentTimeMillis()/1000&&desktop.optBoolean("locked")&&desktop.optString("user")==user&&desktop.optString("challenge")==challenge}
        status="请在手机完成密码输入和生物识别"
        vault.authenticate(peerScope+"|"+user,valid,{bytes->
            if(valid()){
                sendDesktop(JSONObject().put("action","unlock").put("challenge",challenge).put("user",user).put("secret",String(bytes,Charsets.UTF_8)).put("request_id",UUID.randomUUID().toString()))
                desktop.remove("challenge")
            }
        },{message->status=message})
    }
    private fun checkSession(request:JSONObject){check(connected&&expires>System.currentTimeMillis()/1000&&request.optString("target")==target&&request.optString("session_id")==sessionId){"远控会话已失效"}}
    private fun snapshot()=JSONObject().put("controller_supported",true).put("host_supported",true).put("host_running",hostRunning).put("host_pending",pending).put("error",error).put("sessions",JSONArray().apply {
        if(viewer!=0L)put(JSONObject().put("target",target).put("session_id",sessionId).put("name",target).put("platform",peerPlatform).put("connected",connected).put("status",status).put("error",desktop.optString("capture_error")).put("frames_received",frames).put("keyboard_active",keyboard?.ready()==true).put("pip_active",activity.isInPictureInPictureMode).put("viewer_capabilities",JSONObject().put("local_controls",true).put("pip",localControls.pipSupported()).put("peripherals",true)).put("peripherals",localControls.peripherals()).put("apps",apps).put("settings",viewerSettings?.snapshot()?:JSONObject()).put("desktop",publicDesktop()).put("windows",JSONArray(windows.values.toList())))
    })
    fun viewerStatus(token:Long,message:String){main.post {
        if(token!=generation)return@post
        status=message
        if(message.startsWith("connected to host:")){connected=true;HiLinkaRemoteDiagnostics.event("connect.ready");sendQuality();if(viewerSettings?.snapshot()?.optBoolean("audio")==true)applyViewerSettings(JSONObject().put("audio",true));OpenUUNativeBridge.nativeRequestAppList(viewer);OpenUUNativeBridge.nativeStartRemoteSession(viewer,BUNDLE,DESKTOP)}
        else if(message.contains("disconnected")||message.startsWith("connect failed:")){disconnectViewer("远端连接结束或建立失败");status=message}
    }}
    /** 控制回调统一回主线程，保留光标形状供稍后挂载的窗口使用。 */
    fun viewerControl(token:Long,json:String){main.post {
        if(token!=generation)return@post
        val event=runCatching{JSONObject(json)}.getOrNull()?:return@post
        when(event.optString("type")) {
            "desktop_state"->{
                val next=runCatching{JSONObject(event.getString("desktop_json"))}.getOrNull()?:return@post
                if(next.optString("action")=="clipboard"){clipboard.receive(next.optString("text"));return@post}
                if(desktop.optString("challenge")!=next.optString("challenge")||desktop.optString("user")!=next.optString("user")||!next.optBoolean("locked"))vault.cancel()
                desktop=next;if(next.has("locked")&&!next.optBoolean("locked"))promptedForLock=false;clipboard.enable(next.optBoolean("clipboard"))
                // 只有主机确认已解锁才显示成功；密码拒绝和超时都交给用户主动重试。
                when(next.optString("unlock_state")){
                    "submitted"->{HiLinkaRemoteDiagnostics.event("unlock.submitted");status="已提交解锁，正在等待系统确认"}
                    "succeeded"->if(next.has("locked")&&!next.optBoolean("locked")){HiLinkaRemoteDiagnostics.event("unlock.succeeded");status="远端已解锁"}
                    "failed"->{HiLinkaRemoteDiagnostics.event("unlock.failed");status=next.optString("message").ifBlank{"系统未能解锁，请检查密码后重新验证"}}
                }
                if(pendingFiles&&next.optString("request_id")==fileRequest&&next.optBoolean("ok")&&next.optBoolean("files_enabled")&&viewerSettings?.snapshot()?.optBoolean("view_only")!=true){
                    pendingFiles=false;fileRequest=""
                    files?.close();val handle=viewer;val expected=generation
                    files=HiLinkaRemoteFiles(activity,handle,{connected&&viewer==handle&&generation==expected&&expires>System.currentTimeMillis()/1000&&viewerSettings?.snapshot()?.optBoolean("view_only")!=true},{status=it},{runCatching{revokeFiles()}.onFailure{status="文件授权撤销失败，连接已关闭"}}).also{it.open()}
                }
                if(pendingFiles&&next.optString("request_id")==fileRequest&&next.has("ok")&&!next.optBoolean("ok")){revokeFiles()}
                if(viewerSettings?.snapshot()?.optBoolean("view_only")==true&&next.optBoolean("files_enabled"))revokeFiles()
                if(next.has("ok")&&!next.optBoolean("ok"))status=next.optString("message").ifBlank{"远端拒绝操作，请刷新状态后重试"}
                if(pendingUnlock.isNotEmpty()&&next.optString("request_id")==pendingUnlock){pendingUnlock="";unlock()}else maybeAutoUnlock()
            }
            "fs_response","fs_transfer_progress"->files?.control(event)
            "list_apps_resp"->apps=event.optJSONArray("apps")?:JSONArray()
            "cursor","cursor_update"->{
                cursorKind=event.optString("kind").ifBlank{"arrow"}
                for(surface in surfaces.values)surface.cursorKind(cursorKind)
            }
            "cursor_position"->{
                // 被控端光标归一化位置:键盘平移模式下让光标附近区域露在键盘上方。
                val x=event.optDouble("x",Double.NaN).toFloat()
                val y=event.optDouble("y",Double.NaN).toFloat()
                for(surface in surfaces.values)surface.cursorPos(x,y)
            }
        }
    }}
    fun viewerVideo(token:Long,codec:Int,flags:Int,id:Int,ts:Long,w:Int,h:Int,data:ByteArray){
        if(token!=generation||data.size>4*1024*1024)return
        val gate=frameGate
        if(!gate.acquire(id,flags)){
            if(requestScheduled.compareAndSet(false,true))main.post {
                requestScheduled.set(false)
                if(token!=generation)return@post
                for(window in gate.takeRequests()){
                    val now=android.os.SystemClock.uptimeMillis()
                    if(now-(keyframeRequests[window]?:0)>=1000){
                        keyframeRequests[window]=now
                        OpenUUNativeBridge.nativeRequestKeyframe(viewer,window)
                    }
                }
            }
            return
        }
        main.post {
            try {
                if(token!=generation||!connected||id in closed)return@post
                if(!windows.containsKey(id)&&windows.size>=32)return@post
                if(frames==0L)HiLinkaRemoteDiagnostics.event("video.first_frame")
                frames++;windows[id]=JSONObject().put("window_id",id).put("title",target).put("width",w).put("height",h)
                surfaces[id]?.video(codec,flags,ts,w,h,data)
            }finally{gate.release()}
        }
    }
    fun captureFailed(message:String){error=message;pending=false;captureStopped()}
    fun captureStopped(){hostRunning=false;subscribed=false;OpenUUNativeBridge.nativeStopHost(host)}
    fun startHost(){check(expires>System.currentTimeMillis()/1000&&profile.optBoolean("host_enabled"));val result=OpenUUNativeBridge.nativeStartHost(host,port,accessCode);check(result.substringBefore(":").toIntOrNull()?.let{it>0}==true){"无法监听私网被控端口"};hostRunning=true;error=""}
    fun sendFrame(codec:Int,flags:Int,ts:Long,w:Int,h:Int,data:ByteArray){if(isHostAuthorized()&&subscribed)OpenUUNativeBridge.nativeSendVideoFrame(host,codec,flags,DESKTOP,ts,w,h,data,data.size)}
    private fun stopHost(){pending=false;hostRunning=false;subscribed=false;OpenUUNativeBridge.nativeStopHost(host);activity.stopService(Intent(activity,HiLinkaRemoteCaptureService::class.java))}
    /** 仅在真实会话结束时记录固定原因,不记录身份、挑战、剪贴板或凭据。
     *  空闲或已结束的清理幂等跳过:closed 每个会话恰好记录一次(句柄经生命周期认领)。 */
    private fun disconnectViewer(reason:String){
        val handle=lifecycle.claimSession()?:return
        closeViewerSession(handle,reason)
    }
    private fun closeViewerSession(handle:Long,reason:String){
        files?.close();files=null;pendingFiles=false;fileRequest="";fileDeadline=0;hardware.release();keyboard?.release();keyboard=null;powerConfirmation.close();audioEnabled=false;audioPlayer?.release();audioPlayer=null;localControls.close()
        HiLinkaRemoteDiagnostics.event("connect.closed")
        android.util.Log.i("HiLinkaRemote","出站会话结束：$reason");promptedForLock=false;vault.cancel();pendingUnlock="";clipboard.enable(false);desktop=JSONObject();viewerSettings=null;peerScope="";generation++;cursorKind="arrow";frameGate=HiLinkaRemoteFrameGate();keyframeRequests.clear();connected=false;closed.clear();surfaces.values.forEach{it.release()};surfaces.clear();windows.clear();OpenUUNativeBridge.nativeDisconnect(handle);OpenUUNativeBridge.nativeDestroyRuntime(handle);viewer=0
    }
    /** 应用进入后台时取消凭据验证，生物识别自身的焦点变化不等于后台。 */
    fun suspendCredentials(){hardware.release();vault.cancel();pendingUnlock=""}
    private fun invalidate(){if(lifecycle.invalidate{closeViewerSession(it,"原生授权到期或运行环境失效")})stopHost()}
    fun destroy(){if(destroyed)return;destroyed=true;main.removeCallbacks(tick);invalidate();OpenUUNativeBridge.nativeDestroyRuntime(host);host=0;if(active===this)active=null}
    override fun onControl(json:String){val token=generation;main.post {
        if(token!=generation)return@post
        if(!isHostAuthorized()||json.length>1048576)return@post
        val event=runCatching{JSONObject(json)}.getOrNull()?:return@post
        when(event.optString("type")) {
            "start_session"->{subscribed=true;HiLinkaRemoteCaptureService.active?.setStreaming(true)}
            "request_keyframe"->HiLinkaRemoteCaptureService.active?.requestKeyframe()
            "list_apps_req"->OpenUUNativeBridge.nativeSendAppListJson(host,"[]")
            "stop_session"->{subscribed=false;HiLinkaRemoteCaptureService.active?.setStreaming(false)}
            "mouse","scroll","key","text_commit"->if(subscribed)HiLinkaRemoteInputService.active?.input(event)
        }
    }}
    override fun onStatus(msg:String){main.post{
        if(msg.startsWith("host error"))error="被控端连接失败"
        if(msg=="client disconnected"){subscribed=false;HiLinkaRemoteCaptureService.active?.setStreaming(false)}
    }}
    override fun onVideo(codec:Int,flags:Int,windowId:Int,timestampUs:Long,width:Int,height:Int,data:ByteArray){}
    override fun onAudio(codec:Int,flags:Int,channels:Int,sampleRate:Int,timestampUs:Long,data:ByteArray){}
    override fun onProbeResult(json:String){}
}
