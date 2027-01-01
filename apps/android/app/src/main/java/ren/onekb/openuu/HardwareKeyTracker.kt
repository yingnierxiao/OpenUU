package ren.onekb.openuu

/** 硬件按键按下的纯状态机:键盘生产代码与单元测试共用同一实现,不依赖 Android 运行时。
 *  按下按 androidKeyCode 记录;释放走"先清表再逐发"路径,保证同一次按下恰好释放一次。 */
class HardwareKeyTracker {
    private val pressed = mutableMapOf<Int, Pair<Int, Int>>()

    fun press(androidKeyCode: Int, macCode: Int, mods: Int) {
        pressed[androidKeyCode] = macCode to mods
    }

    fun remove(androidKeyCode: Int): Pair<Int, Int>? = pressed.remove(androidKeyCode)

    fun contains(androidKeyCode: Int): Boolean = pressed.containsKey(androidKeyCode)

    /** 先清表再逐发:无论重入多少次,同一次按下只释放一次;回调参数固定为(macCode, down=false, repeat=false, 按下时的 mods 或 null)。 */
    fun releaseAllActive(invoke: (macCode: Int, down: Boolean, repeat: Boolean, mods: Int?) -> Unit) {
        if (pressed.isEmpty()) return
        val entries = pressed.values.toList()
        pressed.clear()
        for ((macCode, mods) in entries) invoke(macCode, false, false, if (mods != 0) mods else null)
    }

    val activePressCount: Int get() = pressed.size
}
