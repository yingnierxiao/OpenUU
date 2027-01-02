package ren.onekb.openuu

import android.view.InputDevice
import android.view.KeyEvent

/** 外接键盘及手柄按键映射复用有界键码协议；软键盘仍由 IME 处理，不截获组合输入。 */
class HiLinkaRemoteHardware(private val send:(Int,Boolean,Boolean,Int)->Unit) {
    private val pressed=HardwareKeyTracker()
    fun key(event:KeyEvent,enabled:Boolean):Boolean {
        if(event.action==KeyEvent.ACTION_UP){
            val pair=pressed.remove(event.keyCode)?:return false
            send(pair.first,false,false,pair.second);return true
        }
        if(!enabled||event.action!=KeyEvent.ACTION_DOWN||event.deviceId<0)return false
        val gamepad=event.isFromSource(InputDevice.SOURCE_GAMEPAD)||event.isFromSource(InputDevice.SOURCE_JOYSTICK)
        val code=if(gamepad)when(event.keyCode){
            KeyEvent.KEYCODE_BUTTON_A->49;KeyEvent.KEYCODE_BUTTON_B->53;KeyEvent.KEYCODE_BUTTON_X->14;KeyEvent.KEYCODE_BUTTON_Y->15
            KeyEvent.KEYCODE_BUTTON_START->36;KeyEvent.KEYCODE_BUTTON_SELECT->48
            else->HiLinkaRemoteKeys.code(event.keyCode)
        }else HiLinkaRemoteKeys.code(event.keyCode)
        if(code==null)return false
        val mods=HiLinkaRemoteKeys.modifiers(event)
        pressed.press(event.keyCode,code,mods);send(code,true,event.repeatCount>0,mods);return true
    }
    fun release(){pressed.releaseAllActive{code,_,_,mods->send(code,false,false,mods?:0)}}
}
