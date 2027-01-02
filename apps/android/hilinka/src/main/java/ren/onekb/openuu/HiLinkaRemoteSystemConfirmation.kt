package ren.onekb.openuu
import android.app.Activity
import android.app.AlertDialog

/** 电源操作始终在本地二次确认后提交，回调重新核验目标与会话；测试只注入虚构发送器。 */
class HiLinkaRemoteSystemConfirmation(private val activity:Activity) {
    private var dialog:AlertDialog?=null
    fun show(operation:String,valid:()->Boolean,send:()->Unit){
        require(operation in setOf("restart","shutdown"))
        close()
        dialog=AlertDialog.Builder(activity).setTitle(if(operation=="restart")"重启远端电脑？" else "关闭远端电脑？")
            .setMessage("远端未保存的内容可能丢失，当前远控会断开。请确认操作的目标设备。")
            .setNegativeButton("取消",null).setPositiveButton("确认执行"){_,_->if(valid())send()}.create().also{it.show()}
    }
    fun close(){dialog?.dismiss();dialog=null}
}
