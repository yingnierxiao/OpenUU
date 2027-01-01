package ren.onekb.openuu

import android.app.Activity
import android.app.AlertDialog
import android.view.View
import android.view.WindowManager
import android.widget.TextView

/** 生物识别通过后在本机核对真正待发送的字节；不记录、复制或通过状态接口返回密码片段。 */
class HiLinkaCredentialPreview(private val activity: Activity, private val secret: ByteArray) {
    private var dialog: AlertDialog? = null
    private var label: TextView? = null

    fun show(valid: () -> Boolean, send: (ByteArray) -> Unit, finish: (String?) -> Unit) {
        val text = secret.decodeToString(throwOnInvalidSequence = true)
        val count = text.codePointCount(0, text.length)
        label = TextView(activity).apply {
            setPadding(32, 20, 32, 20)
            this.text = "待发送密码：${HiLinkaSecretMask.format(secret)}\n共 $count 个字符\n首尾空格显示为 ␠；三个字符以内全部隐藏。"
            setTextIsSelectable(false)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        }
        dialog = AlertDialog.Builder(activity)
            .setTitle("核对后提交远端")
            .setMessage("这里只显示首尾字符，中间保持隐藏。请核对账户登录密码，确认后仅提交一次。")
            .setView(label)
            .setNegativeButton("取消") { _, _ -> close(); finish("已取消解锁提交") }
            .setPositiveButton("确认并解锁") { _, _ ->
                try {
                    if (!valid()) finish("远端锁屏授权已变化，请重新验证")
                    else { send(secret); finish(null) }
                } finally { close() }
            }.create().also {
                it.setCanceledOnTouchOutside(false)
                it.setOnCancelListener { close(); finish("已取消解锁提交") }
                it.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                it.show()
            }
    }

    /** 超时、断开、切换目标或用户取消时立即清零，不留下可重用的待发送缓冲。 */
    fun close() {
        secret.fill(0)
        label?.text = ""
        label = null
        dialog?.dismiss()
        dialog = null
    }
}
