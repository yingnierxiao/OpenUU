package ren.onekb.openuu

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager

/** 文本剪贴板只在用户启用、应用在前台且远端解锁后同步，敏感条目不外发。 */
class HiLinkaRemoteClipboard(private val activity:Activity,private val allowed:()->Boolean,private val send:(String)->Unit,private val error:(String)->Unit) {
    private val clipboard=activity.getSystemService(ClipboardManager::class.java)
    private var enabled=false
    private var last=""
    private val listener=ClipboardManager.OnPrimaryClipChangedListener{if(enabled&&activity.hasWindowFocus()&&allowed())try{push()}catch(_:Exception){enable(false);error("文字剪贴板发送失败，已停止同步")}}
    /** 开关与会话绑定，关闭时移除监听并清除去重文本。 */
    fun enable(value:Boolean){if(enabled==value)return;enabled=value;if(value)clipboard.addPrimaryClipChangedListener(listener)else{clipboard.removePrimaryClipChangedListener(listener);last=""}}
    /** 显式发送或前台事件均拒绝敏感剪贴板、非文本和过长内容。 */
    fun push(){
        check(activity.hasWindowFocus()&&enabled&&allowed()){"请在前台开启剪贴板且解锁远端"}
        val clip=clipboard.primaryClip?:return
        if(clip.description.extras?.getBoolean("android.content.extra.IS_SENSITIVE",false)==true)return
        val text=clip.getItemAt(0).text?.toString()?:return
        if(text.toByteArray(Charsets.UTF_8).size>65_536||text==last)return
        last=text;send(text)
    }
    /** 仅前台原生接收写系统剪贴板，正文不进入网页或状态快照。 */
    fun receive(text:String){if(!activity.hasWindowFocus()||!enabled||!allowed()||text.toByteArray(Charsets.UTF_8).size>65_536)return;last=text;clipboard.setPrimaryClip(ClipData.newPlainText("HiLinka 远端文字",text))}
}
