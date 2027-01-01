package ren.onekb.openuu

/** 硬件按键发送时机的纯门控判定，可脱离 Android 运行时单测。 */
object HiLinkaKeyGate {
    /** 新按下(down=true)要求窗口焦点与原会话绑定;释放(down=false)不再要求焦点,但仍要求原会话绑定——
     * 失焦触发的硬件按键释放不能被焦点拦截,否则 Ctrl/Alt 等会残留在远端;会话失效后旧键盘的释放也不得进入新会话。 */
    fun canEmit(down: Boolean, accepting: Boolean, focused: Boolean, liveSession: Boolean): Boolean =
        accepting && liveSession && (focused || !down)
}
