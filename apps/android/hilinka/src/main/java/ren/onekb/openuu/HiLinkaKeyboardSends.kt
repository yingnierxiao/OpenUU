package ren.onekb.openuu

/** 键盘原生发送绑定(纯类,生产与单测共用):原生会话句柄在键盘创建时冻结。
 *  会话清理认领句柄清零后,失焦/断线触发的硬件键抬起与文本提交仍发向冻结的原句柄,
 *  不会发给 0 或后继会话句柄;新按下的门控(焦点/会话)仍由键盘自身的 keyEventEmitter 把关。 */
class HiLinkaKeyboardSends(
    private val handleAtCreation: Long,
    private val windowId: Int,
    private val commitText: (handle: Long, windowId: Int, text: String) -> Boolean,
    private val sendKey: (handle: Long, windowId: Int, code: Int, down: Boolean, repeat: Boolean, mods: Int) -> Boolean,
    private val onKeyFailure: () -> Unit,
    private val onTextFailure: () -> Unit,
) {
    /** 文本提交:冻结句柄;失败时由生产回调收起键盘。 */
    val textCommit: (String) -> Unit = { text ->
        if (!commitText(handleAtCreation, windowId, text)) onTextFailure()
    }

    /** 硬件按键:冻结句柄;抬起与按下同样发向创建时的原生句柄。 */
    val keyEvent: (Int, Boolean, Boolean, Int?) -> Unit = { code, down, repeat, mods ->
        if (!sendKey(handleAtCreation, windowId, code, down, repeat, mods ?: 0)) onKeyFailure()
    }
}