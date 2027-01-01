package ren.onekb.openuu

import android.app.Activity
import android.content.Context
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.FrameLayout

/** 用上游原生 IME 承接输入，Rune 仅显示工具条；每次发送重新核验会话与窗口。 */
class HiLinkaRemoteKeyboard(private val activity: Activity, macHost: Boolean, private val valid: () -> Boolean,
    private val sendText: (String) -> Unit, private val sendKey: (Int, Boolean, Boolean, Int) -> Unit) : DirectRemoteImeEditText(activity) {
    private val input = HiLinkaImeBuffer()
    private var accepting = false
    private val imm get() = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
    init {
        isMacHost = macHost; alpha=0f
        importantForAutofill=View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        imeOptions=imeOptions or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING or EditorInfo.IME_FLAG_NO_FULLSCREEN
        onCommitCallback={ value -> if(ready()) input.send(value,sendText,{tap(it)}) }
        onBackspaceCallback={ repeat -> if(ready()){sendKey(51,true,repeat,0);sendKey(51,false,false,0)} }
        onKeyTapCallback={ code,repeat -> if(ready()){sendKey(code,true,repeat,0);sendKey(code,false,false,0)} }
        onShortcutTapCallback={ code,mods -> tap(code,mods) }
        onKeyEventCallback={ code,down,repeat,mods -> if(ready()) sendKey(code,down,repeat,mods ?: 0) }
    }
    fun show() {
        check(valid()){ "远控输入授权已失效" }
        if(parent==null)activity.findViewById<FrameLayout>(android.R.id.content).addView(this,FrameLayout.LayoutParams(1,1))
        accepting=true;requestFocus()
        post { if(ready())imm.showSoftInput(this,InputMethodManager.SHOW_IMPLICIT) }
    }
    fun ready()=accepting&&hasWindowFocus()&&valid()
    fun tap(code:Int,mods:Int=0){if(ready()){sendKey(code,true,false,mods);sendKey(code,false,false,mods)}}
    /** 先撤销输入再收起系统键盘，阻止失焦时的旧组合文本跨窗口提交。 */
    fun hide(){if(accepting)HiLinkaRemoteDiagnostics.event("keyboard.closed");releaseAllActiveHardwarePresses();accepting=false;resetToSentinel();imm.hideSoftInputFromWindow(windowToken,0);clearFocus()}
    fun release(){hide();(parent as? android.view.ViewGroup)?.removeView(this)}
    override fun onWindowFocusChanged(focused:Boolean){super.onWindowFocusChanged(focused);if(!focused)hide()}
}
