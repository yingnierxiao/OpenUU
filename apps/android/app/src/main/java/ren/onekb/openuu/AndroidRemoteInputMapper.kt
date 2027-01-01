package ren.onekb.openuu

import android.view.PointerIcon as AndroidPointerIcon

internal fun isRemoteMacHost(remotePeerOs: String): Boolean {
    val normalized = remotePeerOs.trim().lowercase()
    return normalized.isEmpty() || normalized == "macos" || normalized == "darwin"
}

internal fun isRemoteTextInputCursor(cursorKind: String): Boolean {
    return when (cursorKind.trim().lowercase()) {
        "ibeam", "text" -> true
        else -> false
    }
}

/**
 * Evaluates a Host `CursorUpdate` arriving [elapsedSinceTapMs] after a single left-click tap:
 * - `"OPEN"`: cursor confirmed as I-beam/text within the post-click window -> open floating IME.
 * - `"CANCEL"`: tap expired or non-text cursor confirmed after the post-click settle window.
 * - `"WAIT"`: non-text cursor arrived immediately (< 130ms) while Electron/WebView may still switch to I-beam.
 */
internal fun evaluateAutoImeCursorReceipt(
    cursorKind: String,
    elapsedSinceTapMs: Long,
    maxWindowMs: Long = 520L,
    settleWindowMs: Long = 130L
): String {
    if (elapsedSinceTapMs < 0L || elapsedSinceTapMs > maxWindowMs) return "CANCEL"
    if (isRemoteTextInputCursor(cursorKind)) return "OPEN"
    return if (elapsedSinceTapMs >= settleWindowMs) "CANCEL" else "WAIT"
}

/**
 * Computes the temporary upward canvas shift (in pixels) needed to keep the tapped/focused remote Y
 * visible above the floating input bar + system soft keyboard without shrinking the video scale.
 */
internal fun computeImeCanvasLiftPx(
    containerHeightPx: Float,
    videoTopPx: Float,
    videoHeightPx: Float,
    effectiveScale: Float,
    userPanY: Float,
    focusNormY: Float?,
    bottomOccludedPx: Float,
    clearancePx: Float
): Float {
    val targetNormY = focusNormY ?: return 0f
    if (bottomOccludedPx <= 1f || containerHeightPx <= 1f || videoHeightPx <= 1f) return 0f
    val videoCenterY = videoTopPx + videoHeightPx / 2f
    val focusScreenY = (videoTopPx + targetNormY.coerceIn(0f, 1f) * videoHeightPx - videoCenterY) *
        effectiveScale.coerceAtLeast(0.1f) + videoCenterY + userPanY
    val safeBottomY = (containerHeightPx - bottomOccludedPx - clearancePx)
        .coerceAtLeast(containerHeightPx * 0.20f)
    if (focusScreenY <= safeBottomY) return 0f
    return (focusScreenY - safeBottomY).coerceIn(0f, containerHeightPx * 0.68f)
}

internal fun resolveRemotePointerIconType(cursorKind: String): Int = when (cursorKind.trim().lowercase()) {
    "ibeam", "text" -> AndroidPointerIcon.TYPE_TEXT
    "pointing_hand", "hand", "pointer" -> AndroidPointerIcon.TYPE_HAND
    "resize_lr", "resize_left", "resize_right" -> AndroidPointerIcon.TYPE_HORIZONTAL_DOUBLE_ARROW
    "resize_ud", "resize_up", "resize_down" -> AndroidPointerIcon.TYPE_VERTICAL_DOUBLE_ARROW
    "open_hand" -> AndroidPointerIcon.TYPE_GRAB
    "closed_hand" -> AndroidPointerIcon.TYPE_GRABBING
    "crosshair" -> AndroidPointerIcon.TYPE_CROSSHAIR
    else -> AndroidPointerIcon.TYPE_ARROW
}

/**
 * Translates Android physical keyboard modifier state to OpenUU wire modifiers.
 *
 * When controlling a macOS host from an Android tablet, the Android OS frequently reserves
 * Meta/Command chords (such as Meta+A for screenshot, Meta+H for Home, Meta+N for notifications).
 * Mapping Ctrl -> Command on macOS hosts lets users press Ctrl+A / Ctrl+C / Ctrl+V / etc.
 * reliably while keeping non-conflicting Meta/Command chords working as Command as well.
 */
internal fun resolveHardwareMacModifiers(
    shiftPressed: Boolean,
    ctrlPressed: Boolean,
    altPressed: Boolean,
    metaPressed: Boolean,
    mapCtrlToMacCommand: Boolean
): Int {
    var mods = 0
    if (shiftPressed) mods = mods or MacModifiers.SHIFT
    if (altPressed) mods = mods or MacModifiers.OPTION
    if (ctrlPressed) {
        mods = mods or if (mapCtrlToMacCommand) MacModifiers.COMMAND else MacModifiers.CONTROL
    }
    if (metaPressed) {
        mods = mods or MacModifiers.COMMAND
    }
    return mods
}

internal fun resolveContextMenuShortcut(menuId: Int, isMacHost: Boolean): Pair<Int, Int>? {
    val primaryMod = if (isMacHost) MacModifiers.COMMAND else MacModifiers.CONTROL
    return when (menuId) {
        android.R.id.selectAll -> MacKeyCodes.A to primaryMod
        android.R.id.copy -> MacKeyCodes.C to primaryMod
        android.R.id.cut -> MacKeyCodes.X to primaryMod
        android.R.id.paste, android.R.id.pasteAsPlainText -> MacKeyCodes.V to primaryMod
        android.R.id.undo -> MacKeyCodes.Z to primaryMod
        android.R.id.redo -> if (isMacHost) {
            MacKeyCodes.Z to (MacModifiers.COMMAND or MacModifiers.SHIFT)
        } else {
            MacKeyCodes.Y to MacModifiers.CONTROL
        }
        else -> null
    }
}

/**
 * Decides whether `View.dispatchKeyEventPreIme` should intercept a physical keyboard event
 * before Android's `ImeInputStage` (`InputMethodService.onKeyDown` / `onKeyUp`).
 *
 * CRITICAL: Never intercept `KeyEvent.ACTION_DOWN` in `dispatchKeyEventPreIme`!
 * On Android tablets with an external keyboard, Chinese IMEs (Sogou, Baidu, iFlytek, WeType,
 * Huawei Celia, Xiaomi, Samsung, Gboard, etc.) frequently hold uncommitted Pinyin letters inside
 * the IME's own candidate window without setting a composing span on the target `EditText`.
 * Intercepting `ACTION_DOWN` pre-IME steals `Space` (candidate selection), `Backspace` (Pinyin
 * deletion), `Enter` (English commit), `Esc`, `Arrows`, and `Ctrl+Space` before the IME sees them.
 *
 * Only intercept `KeyEvent.ACTION_UP` pre-IME when the key's `ACTION_DOWN` was already declined
 * by the IME and tracked as forwarded to the remote host, guaranteeing balanced key-up delivery.
 */
internal fun shouldReleaseTrackedKeyPreIme(action: Int, isKeyTracked: Boolean): Boolean {
    return action == android.view.KeyEvent.ACTION_UP && isKeyTracked
}

internal data class SentinelBufferDiff(
    val composingPreview: String,
    val isComposing: Boolean,
    val commitDelta: String,
    val backspaceCount: Int,
    val nextCommittedPrefixLen: Int,
    val shouldResetToSentinel: Boolean
)

/**
 * Evaluates the current `DirectRemoteImeEditText` text buffer (`IME_SENTINEL` + any IME edits)
 * without mutating `Editable` while an inline composing span (`[compStart, compEnd)`) is active.
 */
internal fun evaluateSentinelBufferDiff(
    rawText: String,
    compStart: Int,
    compEnd: Int,
    committedPrefixLen: Int,
    sentinelChar: Char = '\u200B',
    sentinelLen: Int = 4
): SentinelBufferDiff {
    val expectedSentinel = sentinelChar.toString().repeat(sentinelLen)
    if (compStart >= 0 && compEnd > compStart && compEnd <= rawText.length) {
        val preview = buildString {
            for (i in compStart until compEnd) {
                val ch = rawText[i]
                if (ch != sentinelChar) append(ch)
            }
        }
        val prefixCommitted = buildString {
            for (i in 0 until compStart) {
                val ch = rawText[i]
                if (ch != sentinelChar) append(ch)
            }
        }
        val safePrevLen = committedPrefixLen.coerceIn(0, prefixCommitted.length)
        val delta = if (prefixCommitted.length > safePrevLen) {
            prefixCommitted.substring(safePrevLen)
        } else {
            ""
        }
        return SentinelBufferDiff(
            composingPreview = preview,
            isComposing = true,
            commitDelta = delta,
            backspaceCount = 0,
            nextCommittedPrefixLen = prefixCommitted.length,
            shouldResetToSentinel = false
        )
    }

    var sentinelCount = 0
    val committed = StringBuilder()
    for (ch in rawText) {
        if (ch == sentinelChar) sentinelCount++ else committed.append(ch)
    }
    val committedStr = committed.toString()

    if (committedStr.isNotEmpty()) {
        val delta = if (committedPrefixLen in 1..committedStr.length) {
            committedStr.substring(committedPrefixLen)
        } else {
            committedStr
        }
        return SentinelBufferDiff(
            composingPreview = "",
            isComposing = false,
            commitDelta = delta,
            backspaceCount = 0,
            nextCommittedPrefixLen = 0,
            shouldResetToSentinel = true
        )
    }

    if (sentinelCount < sentinelLen) {
        val deletes = (sentinelLen - sentinelCount).coerceIn(1, 8)
        return SentinelBufferDiff(
            composingPreview = "",
            isComposing = false,
            commitDelta = "",
            backspaceCount = deletes,
            nextCommittedPrefixLen = 0,
            shouldResetToSentinel = true
        )
    }

    return SentinelBufferDiff(
        composingPreview = "",
        isComposing = false,
        commitDelta = "",
        backspaceCount = 0,
        nextCommittedPrefixLen = 0,
        shouldResetToSentinel = rawText != expectedSentinel
    )
}
