package ren.onekb.openuu

import android.view.KeyEvent

/** OpenUU 线上协议使用统一虚拟键码，宿主负责映射到 Mac、Windows 或 Linux。 */
object HiLinkaRemoteKeys {
    private val letters = intArrayOf(0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6)
    private val digits = intArrayOf(29,18,19,20,21,23,22,26,28,25)
    fun named(key: String): Int? = when(key) {
        "enter"->36; "tab"->48; "escape"->53; "backspace"->51; "delete"->117
        "left"->123; "right"->124; "up"->126; "down"->125; "home"->115; "end"->119
        "page_up"->116; "page_down"->121
        else->if(key.length==1&&key[0] in 'a'..'z') letters[key[0]-'a'] else null
    }

    fun code(key: Int): Int? = when (key) {
        KeyEvent.KEYCODE_DEL -> 51; KeyEvent.KEYCODE_FORWARD_DEL -> 117
        KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> 36
        KeyEvent.KEYCODE_TAB -> 48; KeyEvent.KEYCODE_ESCAPE -> 53; KeyEvent.KEYCODE_SPACE -> 49
        KeyEvent.KEYCODE_DPAD_LEFT -> 123; KeyEvent.KEYCODE_DPAD_RIGHT -> 124
        KeyEvent.KEYCODE_DPAD_UP -> 126; KeyEvent.KEYCODE_DPAD_DOWN -> 125
        KeyEvent.KEYCODE_MOVE_HOME -> 115; KeyEvent.KEYCODE_MOVE_END -> 119
        KeyEvent.KEYCODE_PAGE_UP -> 116; KeyEvent.KEYCODE_PAGE_DOWN -> 121
        KeyEvent.KEYCODE_F1 -> 122; KeyEvent.KEYCODE_F2 -> 120; KeyEvent.KEYCODE_F3 -> 99
        KeyEvent.KEYCODE_F4 -> 118; KeyEvent.KEYCODE_F5 -> 96; KeyEvent.KEYCODE_F6 -> 97
        KeyEvent.KEYCODE_F7 -> 98; KeyEvent.KEYCODE_F8 -> 100; KeyEvent.KEYCODE_F9 -> 101
        KeyEvent.KEYCODE_F10 -> 109; KeyEvent.KEYCODE_F11 -> 103; KeyEvent.KEYCODE_F12 -> 111
        in KeyEvent.KEYCODE_A..KeyEvent.KEYCODE_Z -> letters[key-KeyEvent.KEYCODE_A]
        in KeyEvent.KEYCODE_0..KeyEvent.KEYCODE_9 -> digits[key-KeyEvent.KEYCODE_0]
        KeyEvent.KEYCODE_SHIFT_LEFT -> 56; KeyEvent.KEYCODE_SHIFT_RIGHT -> 60
        KeyEvent.KEYCODE_CTRL_LEFT -> 59; KeyEvent.KEYCODE_CTRL_RIGHT -> 62
        KeyEvent.KEYCODE_ALT_LEFT -> 58; KeyEvent.KEYCODE_ALT_RIGHT -> 61
        KeyEvent.KEYCODE_META_LEFT -> 55; KeyEvent.KEYCODE_META_RIGHT -> 54
        else -> null
    }
    fun modifiers(event: KeyEvent): Int = (if(event.isShiftPressed)1 else 0) or (if(event.isCtrlPressed)2 else 0) or (if(event.isAltPressed)4 else 0) or (if(event.isMetaPressed)8 else 0)
    fun special(key: Int): Boolean = key !in KeyEvent.KEYCODE_A..KeyEvent.KEYCODE_Z && key !in KeyEvent.KEYCODE_0..KeyEvent.KEYCODE_9
}
