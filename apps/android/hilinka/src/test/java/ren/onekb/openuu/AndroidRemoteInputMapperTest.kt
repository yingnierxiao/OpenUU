package ren.onekb.openuu

import android.view.PointerIcon as AndroidPointerIcon
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AndroidRemoteInputMapperTest {

    @Test
    fun resolveRemotePointerIconType_mapsIBeamAndDesktopCursors() {
        assertEquals(AndroidPointerIcon.TYPE_TEXT, resolveRemotePointerIconType("ibeam"))
        assertEquals(AndroidPointerIcon.TYPE_TEXT, resolveRemotePointerIconType("text"))
        assertEquals(AndroidPointerIcon.TYPE_TEXT, resolveRemotePointerIconType("  IBeam "))
        assertEquals(AndroidPointerIcon.TYPE_HAND, resolveRemotePointerIconType("pointing_hand"))
        assertEquals(AndroidPointerIcon.TYPE_HAND, resolveRemotePointerIconType("pointer"))
        assertEquals(AndroidPointerIcon.TYPE_HORIZONTAL_DOUBLE_ARROW, resolveRemotePointerIconType("resize_lr"))
        assertEquals(AndroidPointerIcon.TYPE_VERTICAL_DOUBLE_ARROW, resolveRemotePointerIconType("resize_ud"))
        assertEquals(AndroidPointerIcon.TYPE_GRAB, resolveRemotePointerIconType("open_hand"))
        assertEquals(AndroidPointerIcon.TYPE_GRABBING, resolveRemotePointerIconType("closed_hand"))
        assertEquals(AndroidPointerIcon.TYPE_CROSSHAIR, resolveRemotePointerIconType("crosshair"))
        assertEquals(AndroidPointerIcon.TYPE_ARROW, resolveRemotePointerIconType("arrow"))
        assertEquals(AndroidPointerIcon.TYPE_ARROW, resolveRemotePointerIconType(""))
        assertEquals(AndroidPointerIcon.TYPE_ARROW, resolveRemotePointerIconType("unknown"))
    }

    @Test
    fun isRemoteMacHost_detectsMacAndDefault() {
        assertTrue(isRemoteMacHost(""))
        assertTrue(isRemoteMacHost("macos"))
        assertTrue(isRemoteMacHost("Darwin"))
        assertFalse(isRemoteMacHost("windows"))
        assertFalse(isRemoteMacHost("linux"))
        assertFalse(isRemoteMacHost("android"))
    }

    @Test
    fun resolveHardwareMacModifiers_mapsCtrlToCommandForMacHostAndKeepsMetaAsCommand() {
        assertEquals(
            MacModifiers.COMMAND,
            resolveHardwareMacModifiers(
                shiftPressed = false,
                ctrlPressed = true,
                altPressed = false,
                metaPressed = false,
                mapCtrlToMacCommand = true
            )
        )
        assertEquals(
            MacModifiers.COMMAND,
            resolveHardwareMacModifiers(
                shiftPressed = false,
                ctrlPressed = false,
                altPressed = false,
                metaPressed = true,
                mapCtrlToMacCommand = true
            )
        )
        assertEquals(
            MacModifiers.COMMAND or MacModifiers.SHIFT,
            resolveHardwareMacModifiers(
                shiftPressed = true,
                ctrlPressed = true,
                altPressed = false,
                metaPressed = false,
                mapCtrlToMacCommand = true
            )
        )
    }

    @Test
    fun resolveHardwareMacModifiers_preservesRawControlForNonMacHost() {
        assertEquals(
            MacModifiers.CONTROL,
            resolveHardwareMacModifiers(
                shiftPressed = false,
                ctrlPressed = true,
                altPressed = false,
                metaPressed = false,
                mapCtrlToMacCommand = false
            )
        )
        assertEquals(
            MacModifiers.COMMAND or MacModifiers.OPTION,
            resolveHardwareMacModifiers(
                shiftPressed = false,
                ctrlPressed = false,
                altPressed = true,
                metaPressed = true,
                mapCtrlToMacCommand = false
            )
        )
    }

    @Test
    fun resolveContextMenuShortcut_mapsSelectAllAndEditActionsByHostOs() {
        assertEquals(MacKeyCodes.A to MacModifiers.COMMAND, resolveContextMenuShortcut(android.R.id.selectAll, true))
        assertEquals(MacKeyCodes.A to MacModifiers.CONTROL, resolveContextMenuShortcut(android.R.id.selectAll, false))
        assertEquals(MacKeyCodes.C to MacModifiers.COMMAND, resolveContextMenuShortcut(android.R.id.copy, true))
        assertEquals(MacKeyCodes.X to MacModifiers.CONTROL, resolveContextMenuShortcut(android.R.id.cut, false))
        assertEquals(MacKeyCodes.V to MacModifiers.COMMAND, resolveContextMenuShortcut(android.R.id.paste, true))
        assertEquals(
            MacKeyCodes.Z to (MacModifiers.COMMAND or MacModifiers.SHIFT),
            resolveContextMenuShortcut(android.R.id.redo, true)
        )
        assertEquals(MacKeyCodes.Y to MacModifiers.CONTROL, resolveContextMenuShortcut(android.R.id.redo, false))
        assertNull(resolveContextMenuShortcut(0, true))
    }

    @Test
    fun isRemoteTextInputCursor_andAutoImeReceiptEvaluation() {
        assertTrue(isRemoteTextInputCursor("ibeam"))
        assertTrue(isRemoteTextInputCursor("  IBeam "))
        assertTrue(isRemoteTextInputCursor("text"))
        assertFalse(isRemoteTextInputCursor("arrow"))
        assertFalse(isRemoteTextInputCursor("pointing_hand"))

        assertEquals("OPEN", evaluateAutoImeCursorReceipt("ibeam", elapsedSinceTapMs = 25L))
        assertEquals("OPEN", evaluateAutoImeCursorReceipt("ibeam", elapsedSinceTapMs = 110L))
        assertEquals("WAIT", evaluateAutoImeCursorReceipt("arrow", elapsedSinceTapMs = 30L))
        assertEquals("CANCEL", evaluateAutoImeCursorReceipt("arrow", elapsedSinceTapMs = 150L))
        assertEquals("CANCEL", evaluateAutoImeCursorReceipt("ibeam", elapsedSinceTapMs = 650L))
    }

    @Test
    fun computeImeCanvasLiftPx_liftsOnlyWhenTappedPointOccludedByKeyboard() {
        // Top input field (normY = 0.2) is well above keyboard -> zero lift
        assertEquals(
            0f,
            computeImeCanvasLiftPx(
                containerHeightPx = 2000f,
                videoTopPx = 100f,
                videoHeightPx = 1800f,
                effectiveScale = 1f,
                userPanY = 0f,
                focusNormY = 0.2f,
                bottomOccludedPx = 850f,
                clearancePx = 60f
            ),
            0.01f
        )

        // Bottom input field (normY = 0.9 -> y = 1720) occluded by keyboard (safeBottom = 2000 - 850 - 60 = 1090) -> lift 630px
        assertEquals(
            630f,
            computeImeCanvasLiftPx(
                containerHeightPx = 2000f,
                videoTopPx = 100f,
                videoHeightPx = 1800f,
                effectiveScale = 1f,
                userPanY = 0f,
                focusNormY = 0.9f,
                bottomOccludedPx = 850f,
                clearancePx = 60f
            ),
            0.01f
        )
    }

    @Test
    fun shouldReleaseTrackedKeyPreIme_neverInterceptsActionDownBeforeIme() {
        // ACTION_DOWN must NEVER be intercepted pre-IME so external-keyboard Chinese IMEs
        // receive Space (candidate selection) and Backspace (Pinyin deletion) first.
        assertFalse(shouldReleaseTrackedKeyPreIme(android.view.KeyEvent.ACTION_DOWN, isKeyTracked = false))
        assertFalse(shouldReleaseTrackedKeyPreIme(android.view.KeyEvent.ACTION_DOWN, isKeyTracked = true))

        // Untracked ACTION_UP (where ACTION_DOWN was consumed by the IME) must also pass to the IME.
        assertFalse(shouldReleaseTrackedKeyPreIme(android.view.KeyEvent.ACTION_UP, isKeyTracked = false))

        // Tracked ACTION_UP (where ACTION_DOWN was declined by IME and sent to Host) releases cleanly.
        assertTrue(shouldReleaseTrackedKeyPreIme(android.view.KeyEvent.ACTION_UP, isKeyTracked = true))
    }

    @Test
    fun evaluateSentinelBufferDiff_handlesChineseCompositionBackspaceAndPartialCommits() {
        val sentinel = "\u200B\u200B\u200B\u200B"

        // 1. Typing Pinyin "ni" with inline composing span [4, 6): preview shown, zero remote commit/backspace
        val compNi = evaluateSentinelBufferDiff(
            rawText = "${sentinel}ni",
            compStart = 4,
            compEnd = 6,
            committedPrefixLen = 0
        )
        assertTrue(compNi.isComposing)
        assertEquals("ni", compNi.composingPreview)
        assertEquals("", compNi.commitDelta)
        assertEquals(0, compNi.backspaceCount)
        assertFalse(compNi.shouldResetToSentinel)

        // 2. Deleting last Pinyin letter ("n" -> "") leaves intact 4-char sentinel: zero remote Backspace!
        val clearedComp = evaluateSentinelBufferDiff(
            rawText = sentinel,
            compStart = -1,
            compEnd = -1,
            committedPrefixLen = 0
        )
        assertFalse(clearedComp.isComposing)
        assertEquals("", clearedComp.commitDelta)
        assertEquals(0, clearedComp.backspaceCount)
        assertFalse(clearedComp.shouldResetToSentinel)

        // 3. Partial commit ("你" committed before active composing span "hao" at [5, 8)):
        // streams "你" immediately without resetting Editable mid-composition, then streams only "好" on completion!
        val partialCommit = evaluateSentinelBufferDiff(
            rawText = "${sentinel}你hao",
            compStart = 5,
            compEnd = 8,
            committedPrefixLen = 0
        )
        assertTrue(partialCommit.isComposing)
        assertEquals("hao", partialCommit.composingPreview)
        assertEquals("你", partialCommit.commitDelta)
        assertEquals(1, partialCommit.nextCommittedPrefixLen)
        assertFalse(partialCommit.shouldResetToSentinel)

        val finalCommit = evaluateSentinelBufferDiff(
            rawText = "${sentinel}你好",
            compStart = -1,
            compEnd = -1,
            committedPrefixLen = partialCommit.nextCommittedPrefixLen
        )
        assertFalse(finalCommit.isComposing)
        assertEquals("好", finalCommit.commitDelta)
        assertEquals(0, finalCommit.backspaceCount)
        assertEquals(0, finalCommit.nextCommittedPrefixLen)
        assertTrue(finalCommit.shouldResetToSentinel)

        // 4. Idle Backspace deleting 1 sentinel char -> emits 1 remote Backspace and resets sentinel
        val idleDelete = evaluateSentinelBufferDiff(
            rawText = "\u200B\u200B\u200B",
            compStart = -1,
            compEnd = -1,
            committedPrefixLen = 0
        )
        assertEquals("", idleDelete.commitDelta)
        assertEquals(1, idleDelete.backspaceCount)
        assertTrue(idleDelete.shouldResetToSentinel)
    }
}
