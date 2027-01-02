package ren.onekb.openuu

/** 将原生回调归属到创建它的会话，不向 HTML 传递视频帧或访问码。 */
class HiLinkaRemoteViewerListener(private val session:HiLinkaRemoteSession,private val token:Long):NativeCallbackListener {
    override fun onStatus(msg:String)=session.viewerStatus(token,msg)
    override fun onControl(json:String)=session.viewerControl(token,json)
    override fun onVideo(codec:Int,flags:Int,windowId:Int,timestampUs:Long,width:Int,height:Int,data:ByteArray)=session.viewerVideo(token,codec,flags,windowId,timestampUs,width,height,data)
    override fun onAudio(codec:Int,flags:Int,channels:Int,sampleRate:Int,timestampUs:Long,data:ByteArray)=session.viewerAudio(token,codec,flags,channels,sampleRate,timestampUs,data)
    override fun onProbeResult(json:String){}
}
