package ren.onekb.openuu

/** 仅供设备本地安全窗口核对首尾；按 Unicode 码点遮挡，不修改原始密码。 */
class HiLinkaSecretMask {
    companion object {
        fun format(bytes: ByteArray): String {
            val text = bytes.decodeToString(throwOnInvalidSequence = true)
            val count = text.codePointCount(0, text.length)
            if (count <= 3) return "•".repeat(count)
            val first = text.substring(0, text.offsetByCodePoints(0, 1))
            val last = text.substring(text.offsetByCodePoints(0, count - 1))
            return visible(first) + "•".repeat(count - 2) + visible(last)
        }

        /** 将边界空白显示为符号，避免首尾空格被误看成没有内容。 */
        private fun visible(value: String): String = when (value) {
            " " -> "␠"
            "\t" -> "⇥"
            "\r" -> "␍"
            "\n" -> "␊"
            else -> value
        }
    }
}
