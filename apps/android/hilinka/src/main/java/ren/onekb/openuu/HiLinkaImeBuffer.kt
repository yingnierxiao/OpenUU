package ren.onekb.openuu

/** 输入法只保留尚未确认的组合文本；已发送的内容不进入会话状态或日志。 */
class HiLinkaImeBuffer {
    /** CRLF 只产生一次回车；文本与控制键分通道，不能将控制字符当普通字形插入。 */
    fun send(value: String, text: (String) -> Unit, key: (Int) -> Unit) {
        var start = 0
        var index = 0
        while (index < value.length) {
            val code = when (value[index]) { '\r', '\n', '\u0003' -> 36; '\t' -> 48; '\b', '\u007f' -> 51; else -> -1 }
            if (code >= 0) {
                if (index > start) text(value.substring(start, index))
                if (value[index] == '\r' && index + 1 < value.length && value[index + 1] == '\n') index++
                key(code); start = index + 1
            }
            index++
        }
        if (start < value.length) text(value.substring(start))
    }
}
