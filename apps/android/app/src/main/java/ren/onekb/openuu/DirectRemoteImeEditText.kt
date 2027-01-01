package ren.onekb.openuu

import android.content.Context
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.KeyEvent
import android.view.InputDevice
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputConnectionWrapper
import android.widget.EditText

private const val IME_SENTINEL = "\u200B\u200B\u200B\u200B"

/** 从上游 v0.14.0-exp.2 提取的原生 IME，独立界面与嵌入式 SDK 共用同一输入实现。 */
open class DirectRemoteImeEditText(context: Context) : EditText(context) {
    var isMacHost: Boolean = true
    var onCommitCallback: ((String) -> Unit)? = null
    var onBackspaceCallback: ((Boolean) -> Unit)? = null
    var onKeyTapCallback: ((Int, Boolean) -> Unit)? = null
    var onShortcutTapCallback: ((Int, Int) -> Unit)? = null
    var onKeyEventCallback: ((Int, Boolean, Boolean, Int?) -> Unit)? = null
    var onComposingCallback: ((String) -> Unit)? = null

    var lastShownSeq: Long = -1L
    var lastHardwareFocusSeq: Long = -1L
    var wasRequested: Boolean = false
    private var internalMutation: Boolean = false
    private var batchEditDepth: Int = 0
    private var committedPrefixLen: Int = 0
    private val activeHardwarePresses = mutableMapOf<Int, Pair<Int, Int>>()

    fun releaseAllActiveHardwarePresses() {
        if (activeHardwarePresses.isEmpty()) return
        val entries = activeHardwarePresses.values.toList()
        activeHardwarePresses.clear()
        for ((macCode, downMods) in entries) {
            onKeyEventCallback?.invoke(macCode, false, false, if (downMods != 0) downMods else null)
        }
    }

    private fun isComposingNow(): Boolean {
        val s = text ?: return false
        val cs = BaseInputConnection.getComposingSpanStart(s)
        val ce = BaseInputConnection.getComposingSpanEnd(s)
        return cs >= 0 && ce > cs
    }

    private fun extractMacModifiers(event: KeyEvent): Int = resolveHardwareMacModifiers(
        shiftPressed = event.isShiftPressed,
        ctrlPressed = event.isCtrlPressed,
        altPressed = event.isAltPressed,
        metaPressed = event.isMetaPressed,
        mapCtrlToMacCommand = isMacHost
    )

    private fun mapSpecialAndroidKeyCode(keyCode: Int): Int? = when (keyCode) {
        KeyEvent.KEYCODE_DEL -> MacKeyCodes.DELETE
        KeyEvent.KEYCODE_FORWARD_DEL -> MacKeyCodes.FORWARD_DELETE
        KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> MacKeyCodes.RETURN
        KeyEvent.KEYCODE_SPACE -> MacKeyCodes.SPACE
        KeyEvent.KEYCODE_TAB -> MacKeyCodes.TAB
        KeyEvent.KEYCODE_ESCAPE -> MacKeyCodes.ESCAPE
        KeyEvent.KEYCODE_DPAD_LEFT -> MacKeyCodes.LEFT
        KeyEvent.KEYCODE_DPAD_RIGHT -> MacKeyCodes.RIGHT
        KeyEvent.KEYCODE_DPAD_UP -> MacKeyCodes.UP
        KeyEvent.KEYCODE_DPAD_DOWN -> MacKeyCodes.DOWN
        KeyEvent.KEYCODE_MOVE_HOME -> MacKeyCodes.HOME
        KeyEvent.KEYCODE_MOVE_END -> MacKeyCodes.END
        KeyEvent.KEYCODE_PAGE_UP -> MacKeyCodes.PAGE_UP
        KeyEvent.KEYCODE_PAGE_DOWN -> MacKeyCodes.PAGE_DOWN
        KeyEvent.KEYCODE_F1 -> MacKeyCodes.F1
        KeyEvent.KEYCODE_F2 -> MacKeyCodes.F2
        KeyEvent.KEYCODE_F3 -> MacKeyCodes.F3
        KeyEvent.KEYCODE_F4 -> MacKeyCodes.F4
        KeyEvent.KEYCODE_F5 -> MacKeyCodes.F5
        KeyEvent.KEYCODE_F6 -> MacKeyCodes.F6
        KeyEvent.KEYCODE_F7 -> MacKeyCodes.F7
        KeyEvent.KEYCODE_F8 -> MacKeyCodes.F8
        KeyEvent.KEYCODE_F9 -> MacKeyCodes.F9
        KeyEvent.KEYCODE_F10 -> MacKeyCodes.F10
        KeyEvent.KEYCODE_F11 -> MacKeyCodes.F11
        KeyEvent.KEYCODE_F12 -> MacKeyCodes.F12
        else -> null
    }

    private fun mapShortcutAndroidKeyCode(keyCode: Int): Int? = when (keyCode) {
        KeyEvent.KEYCODE_A -> MacKeyCodes.A
        KeyEvent.KEYCODE_B -> MacKeyCodes.B
        KeyEvent.KEYCODE_C -> MacKeyCodes.C
        KeyEvent.KEYCODE_D -> MacKeyCodes.D
        KeyEvent.KEYCODE_E -> MacKeyCodes.E
        KeyEvent.KEYCODE_F -> MacKeyCodes.F
        KeyEvent.KEYCODE_G -> MacKeyCodes.G
        KeyEvent.KEYCODE_H -> MacKeyCodes.H
        KeyEvent.KEYCODE_I -> MacKeyCodes.I
        KeyEvent.KEYCODE_J -> MacKeyCodes.J
        KeyEvent.KEYCODE_K -> MacKeyCodes.K
        KeyEvent.KEYCODE_L -> MacKeyCodes.L
        KeyEvent.KEYCODE_M -> MacKeyCodes.M
        KeyEvent.KEYCODE_N -> MacKeyCodes.N
        KeyEvent.KEYCODE_O -> MacKeyCodes.O
        KeyEvent.KEYCODE_P -> MacKeyCodes.P
        KeyEvent.KEYCODE_Q -> MacKeyCodes.Q
        KeyEvent.KEYCODE_R -> MacKeyCodes.R
        KeyEvent.KEYCODE_S -> MacKeyCodes.S
        KeyEvent.KEYCODE_T -> MacKeyCodes.T
        KeyEvent.KEYCODE_U -> MacKeyCodes.U
        KeyEvent.KEYCODE_V -> MacKeyCodes.V
        KeyEvent.KEYCODE_W -> MacKeyCodes.W
        KeyEvent.KEYCODE_X -> MacKeyCodes.X
        KeyEvent.KEYCODE_Y -> MacKeyCodes.Y
        KeyEvent.KEYCODE_Z -> MacKeyCodes.Z
        KeyEvent.KEYCODE_0, KeyEvent.KEYCODE_NUMPAD_0 -> MacKeyCodes.NUM_0
        KeyEvent.KEYCODE_1, KeyEvent.KEYCODE_NUMPAD_1 -> MacKeyCodes.NUM_1
        KeyEvent.KEYCODE_2, KeyEvent.KEYCODE_NUMPAD_2 -> MacKeyCodes.NUM_2
        KeyEvent.KEYCODE_3, KeyEvent.KEYCODE_NUMPAD_3 -> MacKeyCodes.NUM_3
        KeyEvent.KEYCODE_4, KeyEvent.KEYCODE_NUMPAD_4 -> MacKeyCodes.NUM_4
        KeyEvent.KEYCODE_5, KeyEvent.KEYCODE_NUMPAD_5 -> MacKeyCodes.NUM_5
        KeyEvent.KEYCODE_6, KeyEvent.KEYCODE_NUMPAD_6 -> MacKeyCodes.NUM_6
        KeyEvent.KEYCODE_7, KeyEvent.KEYCODE_NUMPAD_7 -> MacKeyCodes.NUM_7
        KeyEvent.KEYCODE_8, KeyEvent.KEYCODE_NUMPAD_8 -> MacKeyCodes.NUM_8
        KeyEvent.KEYCODE_9, KeyEvent.KEYCODE_NUMPAD_9 -> MacKeyCodes.NUM_9
        KeyEvent.KEYCODE_SPACE -> MacKeyCodes.SPACE
        KeyEvent.KEYCODE_MINUS, KeyEvent.KEYCODE_NUMPAD_SUBTRACT -> MacKeyCodes.MINUS
        KeyEvent.KEYCODE_EQUALS, KeyEvent.KEYCODE_NUMPAD_EQUALS -> MacKeyCodes.EQUAL
        KeyEvent.KEYCODE_LEFT_BRACKET -> MacKeyCodes.LEFT_BRACKET
        KeyEvent.KEYCODE_RIGHT_BRACKET -> MacKeyCodes.RIGHT_BRACKET
        KeyEvent.KEYCODE_BACKSLASH -> MacKeyCodes.BACKSLASH
        KeyEvent.KEYCODE_SEMICOLON -> MacKeyCodes.SEMICOLON
        KeyEvent.KEYCODE_APOSTROPHE -> MacKeyCodes.QUOTE
        KeyEvent.KEYCODE_GRAVE -> MacKeyCodes.GRAVE
        KeyEvent.KEYCODE_COMMA -> MacKeyCodes.COMMA
        KeyEvent.KEYCODE_PERIOD, KeyEvent.KEYCODE_NUMPAD_DOT -> MacKeyCodes.PERIOD
        KeyEvent.KEYCODE_SLASH, KeyEvent.KEYCODE_NUMPAD_DIVIDE -> MacKeyCodes.SLASH
        else -> null
    }

    private fun handlePhysicalKeyEvent(event: KeyEvent): Boolean {
        val action = event.action
        if (action != KeyEvent.ACTION_DOWN && action != KeyEvent.ACTION_UP) return false
        val isFromHardware = (event.device?.isVirtual == false) ||
            ((event.source and InputDevice.SOURCE_KEYBOARD) == InputDevice.SOURCE_KEYBOARD)
        if (!isFromHardware) return false

        val mods = extractMacModifiers(event)
        val hasCmdCtrlAlt = (mods and (MacModifiers.CONTROL or MacModifiers.OPTION or MacModifiers.COMMAND)) != 0
        if (isComposingNow() && !hasCmdCtrlAlt) {
            return false
        }

        val isDown = (action == KeyEvent.ACTION_DOWN)
        val isRepeat = event.repeatCount > 0
        val explicitMods: Int? = if (mods != 0) mods else null

        if (!isDown) {
            val tracked = activeHardwarePresses.remove(event.keyCode)
            if (tracked != null) {
                val (macCode, downMods) = tracked
                onKeyEventCallback?.invoke(macCode, false, false, if (downMods != 0) downMods else null)
                return true
            }
            // If ACTION_DOWN of a special key (e.g. Space, Backspace, Enter, Arrows, Tab, Esc) was
            // consumed by the Android IME to select/delete a candidate and the IME is now idle on
            // ACTION_UP, absorb the orphan ACTION_UP so focus never escapes and nothing leaks remotely.
            if (mapSpecialAndroidKeyCode(event.keyCode) != null) {
                return true
            }
            return false
        }

        val special = mapSpecialAndroidKeyCode(event.keyCode)
        if (special != null) {
            if (isDown) {
                resetToSentinel()
                activeHardwarePresses[event.keyCode] = special to mods
            }
            onKeyEventCallback?.invoke(special, isDown, isRepeat, explicitMods)
            return true
        }
        if (isDown && hasCmdCtrlAlt) {
            val code = mapShortcutAndroidKeyCode(event.keyCode)
            if (code != null) {
                resetToSentinel()
                activeHardwarePresses[event.keyCode] = code to mods
                onKeyEventCallback?.invoke(code, true, isRepeat, mods)
                return true
            }
        }
        return false
    }

    private fun dispatchContextMenuShortcut(id: Int): Boolean {
        val shortcut = resolveContextMenuShortcut(id, isMacHost) ?: return false
        resetToSentinel()
        onShortcutTapCallback?.invoke(shortcut.first, shortcut.second)
        return true
    }

    override fun dispatchKeyEventPreIme(event: KeyEvent): Boolean {
        // Never intercept ACTION_DOWN before the Android IME (`ImeInputStage`)! External-keyboard
        // Chinese IMEs hold uncommitted Pinyin inside their own candidate bar without a composing
        // span on EditText, so they must receive Space, Backspace, Enter, Esc, Arrows, and 1..9 first.
        // Only release keys here whose ACTION_DOWN was already declined by the IME and tracked.
        if (shouldReleaseTrackedKeyPreIme(event.action, activeHardwarePresses.containsKey(event.keyCode))) {
            val tracked = activeHardwarePresses.remove(event.keyCode)
            if (tracked != null) {
                val (macCode, downMods) = tracked
                onKeyEventCallback?.invoke(macCode, false, false, if (downMods != 0) downMods else null)
                return true
            }
        }
        return super.dispatchKeyEventPreIme(event)
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (handlePhysicalKeyEvent(event)) {
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onTextContextMenuItem(id: Int): Boolean {
        if (dispatchContextMenuShortcut(id)) {
            return true
        }
        return super.onTextContextMenuItem(id)
    }

    init {
        background = null
        isCursorVisible = false
        setPadding(0, 0, 0, 0)
        textSize = 1f
        setTextColor(android.graphics.Color.TRANSPARENT)
        isFocusable = true
        isFocusableInTouchMode = true
        isSingleLine = false
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
        imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_ACTION_NONE
        resetToSentinel()

        addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
            override fun afterTextChanged(s: Editable?) {
                flushCommittedTextIfIdle(s)
            }
        })
    }

    private fun flushCommittedTextIfIdle(s: Editable?) {
        if (internalMutation || batchEditDepth > 0 || s == null) return
        val compStart = BaseInputConnection.getComposingSpanStart(s)
        val compEnd = BaseInputConnection.getComposingSpanEnd(s)
        val diff = evaluateSentinelBufferDiff(
            rawText = s.toString(),
            compStart = compStart,
            compEnd = compEnd,
            committedPrefixLen = committedPrefixLen,
            sentinelLen = IME_SENTINEL.length
        )
        committedPrefixLen = diff.nextCommittedPrefixLen
        onComposingCallback?.invoke(diff.composingPreview)

        if (diff.shouldResetToSentinel) {
            resetToSentinel()
        }
        if (diff.commitDelta.isNotEmpty()) {
            onCommitCallback?.invoke(diff.commitDelta)
        } else if (diff.backspaceCount > 0) {
            for (i in 0 until diff.backspaceCount) {
                onBackspaceCallback?.invoke(i > 0 || diff.backspaceCount > 1)
            }
        }
    }

    fun resetToSentinel() {
        internalMutation = true
        committedPrefixLen = 0
        try {
            val editable = text
            if (editable != null) {
                // Mutate the Editable in-place instead of calling setText(), which invokes
                // InputMethodManager.restartInput() and aborts active Android voice dictation.
                BaseInputConnection.removeComposingSpans(editable)
                if (editable.toString() != IME_SENTINEL) {
                    editable.replace(0, editable.length, IME_SENTINEL)
                }
                setSelection(IME_SENTINEL.length)
            } else {
                setText(IME_SENTINEL)
                setSelection(IME_SENTINEL.length)
            }
        } finally {
            internalMutation = false
        }
    }

    fun ensureCursorAtEndIfIdle() {
        val s = text ?: return
        val compStart = BaseInputConnection.getComposingSpanStart(s)
        if (compStart < 0 && selectionStart != s.length) {
            internalMutation = true
            try {
                setSelection(s.length)
            } finally {
                internalMutation = false
            }
        }
    }

    override fun onSelectionChanged(selStart: Int, selEnd: Int) {
        super.onSelectionChanged(selStart, selEnd)
        if (internalMutation) return
        val s = text ?: return
        val compStart = BaseInputConnection.getComposingSpanStart(s)
        if (compStart < 0 && (selStart != s.length || selEnd != s.length)) {
            internalMutation = true
            try {
                setSelection(s.length)
            } finally {
                internalMutation = false
            }
        }
    }

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? {
        val base = super.onCreateInputConnection(outAttrs) ?: return null
        outAttrs.imeOptions = outAttrs.imeOptions or EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_ACTION_NONE
        return object : InputConnectionWrapper(base, true) {
            override fun performContextMenuAction(id: Int): Boolean {
                if (dispatchContextMenuShortcut(id)) {
                    return true
                }
                return super.performContextMenuAction(id)
            }

            private fun isComposingNow(): Boolean {
                val s = text ?: return false
                val cs = BaseInputConnection.getComposingSpanStart(s)
                val ce = BaseInputConnection.getComposingSpanEnd(s)
                return cs >= 0 && ce > cs
            }

            override fun beginBatchEdit(): Boolean {
                val ok = super.beginBatchEdit()
                if (ok) batchEditDepth++
                return ok
            }

            override fun endBatchEdit(): Boolean {
                if (batchEditDepth > 0) batchEditDepth--
                val ok = super.endBatchEdit()
                if (batchEditDepth == 0) {
                    flushCommittedTextIfIdle(text)
                }
                return ok
            }

            override fun performEditorAction(editorAction: Int): Boolean {
                if (!isComposingNow()) {
                    flushCommittedTextIfIdle(text)
                    resetToSentinel()
                    onKeyTapCallback?.invoke(MacKeyCodes.RETURN, false)
                    return true
                }
                return super.performEditorAction(editorAction)
            }

            override fun finishComposingText(): Boolean {
                val result = super.finishComposingText()
                // Voice IMEs often stream via setComposingText() and finalize via finishComposingText(),
                // which strips the composing span without firing TextWatcher.afterTextChanged().
                flushCommittedTextIfIdle(text)
                return result
            }

            override fun commitText(textToCommit: CharSequence?, newCursorPosition: Int): Boolean {
                val result = super.commitText(textToCommit, newCursorPosition)
                flushCommittedTextIfIdle(text)
                return result
            }

            override fun sendKeyEvent(event: KeyEvent): Boolean {
                if (!isComposingNow()) {
                    val isRepeat = event.repeatCount > 0
                    when (event.keyCode) {
                        KeyEvent.KEYCODE_DEL -> {
                            if (event.action == KeyEvent.ACTION_DOWN) {
                                resetToSentinel()
                                onBackspaceCallback?.invoke(isRepeat)
                            }
                            return true
                        }
                        KeyEvent.KEYCODE_FORWARD_DEL -> {
                            if (event.action == KeyEvent.ACTION_DOWN) {
                                resetToSentinel()
                                onKeyTapCallback?.invoke(MacKeyCodes.FORWARD_DELETE, isRepeat)
                            }
                            return true
                        }
                        KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> {
                            if (event.action == KeyEvent.ACTION_DOWN) {
                                resetToSentinel()
                                onKeyTapCallback?.invoke(MacKeyCodes.RETURN, isRepeat)
                            }
                            return true
                        }
                        KeyEvent.KEYCODE_SPACE -> {
                            if (event.action == KeyEvent.ACTION_DOWN) {
                                resetToSentinel()
                                onKeyTapCallback?.invoke(MacKeyCodes.SPACE, isRepeat)
                            }
                            return true
                        }
                        KeyEvent.KEYCODE_TAB -> {
                            if (event.action == KeyEvent.ACTION_DOWN) {
                                resetToSentinel()
                                onKeyTapCallback?.invoke(MacKeyCodes.TAB, isRepeat)
                            }
                            return true
                        }
                        KeyEvent.KEYCODE_ESCAPE -> {
                            if (event.action == KeyEvent.ACTION_DOWN) {
                                resetToSentinel()
                                onKeyTapCallback?.invoke(MacKeyCodes.ESCAPE, false)
                            }
                            return true
                        }
                        KeyEvent.KEYCODE_DPAD_LEFT -> {
                            if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.LEFT, isRepeat)
                            return true
                        }
                        KeyEvent.KEYCODE_DPAD_RIGHT -> {
                            if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.RIGHT, isRepeat)
                            return true
                        }
                        KeyEvent.KEYCODE_DPAD_UP -> {
                            if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.UP, isRepeat)
                            return true
                        }
                        KeyEvent.KEYCODE_DPAD_DOWN -> {
                            if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.DOWN, isRepeat)
                            return true
                        }
                        KeyEvent.KEYCODE_MOVE_HOME -> {
                            if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.HOME, isRepeat)
                            return true
                        }
                        KeyEvent.KEYCODE_MOVE_END -> {
                            if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.END, isRepeat)
                            return true
                        }
                        KeyEvent.KEYCODE_PAGE_UP -> {
                            if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.PAGE_UP, isRepeat)
                            return true
                        }
                        KeyEvent.KEYCODE_PAGE_DOWN -> {
                            if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.PAGE_DOWN, isRepeat)
                            return true
                        }
                        KeyEvent.KEYCODE_F1 -> { if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.F1, false); return true }
                        KeyEvent.KEYCODE_F2 -> { if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.F2, false); return true }
                        KeyEvent.KEYCODE_F3 -> { if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.F3, false); return true }
                        KeyEvent.KEYCODE_F4 -> { if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.F4, false); return true }
                        KeyEvent.KEYCODE_F5 -> { if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.F5, false); return true }
                        KeyEvent.KEYCODE_F6 -> { if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.F6, false); return true }
                        KeyEvent.KEYCODE_F7 -> { if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.F7, false); return true }
                        KeyEvent.KEYCODE_F8 -> { if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.F8, false); return true }
                        KeyEvent.KEYCODE_F9 -> { if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.F9, false); return true }
                        KeyEvent.KEYCODE_F10 -> { if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.F10, false); return true }
                        KeyEvent.KEYCODE_F11 -> { if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.F11, false); return true }
                        KeyEvent.KEYCODE_F12 -> { if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.F12, false); return true }
                    }
                }
                return super.sendKeyEvent(event)
            }
        }
    }
}

