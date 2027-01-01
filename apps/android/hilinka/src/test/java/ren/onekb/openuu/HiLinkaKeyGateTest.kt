package ren.onekb.openuu

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 门控真值表 + 生产按键链路:HardwareKeyTracker 与 keyEventEmitter 均为生产实现,不是测试替身。 */
class HiLinkaKeyGateTest {
    @Test fun gateTruthTable() {
        assertTrue(HiLinkaKeyGate.canEmit(true, accepting = true, focused = true, liveSession = true))
        assertFalse(HiLinkaKeyGate.canEmit(true, accepting = true, focused = false, liveSession = true))
        assertFalse(HiLinkaKeyGate.canEmit(true, accepting = true, focused = true, liveSession = false))
        assertFalse(HiLinkaKeyGate.canEmit(true, accepting = false, focused = true, liveSession = true))
        assertTrue(HiLinkaKeyGate.canEmit(false, accepting = true, focused = false, liveSession = true))
        assertFalse(HiLinkaKeyGate.canEmit(false, accepting = true, focused = true, liveSession = false))
        assertFalse(HiLinkaKeyGate.canEmit(false, accepting = false, focused = true, liveSession = false))
    }

    @Test fun productionChainPressFocusLossReleaseEmitsExactlyOnce() {
        val tracker = HardwareKeyTracker()
        var accepting = true; var focused = true; var live = true
        val sent = mutableListOf<String>()
        val callback = HiLinkaRemoteKeyboard.keyEventEmitter({ accepting }, { focused }, { live }) { code, down, _, mods ->
            sent.add("$code:$down:$mods")
        }
        // 父类 handlePhysicalKeyEvent 语义:按下先记表,再经回调发出
        tracker.press(113, 59, 0)
        callback(59, true, false, 0)
        // 失焦 → hide() → releaseAllActiveHardwarePresses():生产委托走 tracker.releaseAllActive
        focused = false
        tracker.releaseAllActive { code, down, repeat, mods -> callback(code, down, repeat, mods) }
        // 重入(如 release() 再次调 hide()):表已清空,不再产生任何事件
        tracker.releaseAllActive { code, down, repeat, mods -> callback(code, down, repeat, mods) }
        assertEquals(listOf("59:true:0", "59:false:0"), sent)
        assertEquals(0, tracker.activePressCount)
    }

    @Test fun pressWithModifiersReleasesWithOriginalModifiers() {
        val tracker = HardwareKeyTracker()
        var accepting = true; var focused = true; var live = true
        val sent = mutableListOf<String>()
        val callback = HiLinkaRemoteKeyboard.keyEventEmitter({ accepting }, { focused }, { live }) { code, down, _, mods ->
            sent.add("$code:$down:$mods")
        }
        tracker.press(61, 58, 4) // Alt 按下,mods=4
        callback(58, true, false, 4)
        focused = false
        tracker.releaseAllActive { code, down, repeat, mods -> callback(code, down, repeat, mods) }
        assertEquals(listOf("58:true:4", "58:false:4"), sent) // 释放携带按下时的修饰键
    }

    @Test fun staleSessionReleasesNeverLeakIntoNewSession() {
        val tracker = HardwareKeyTracker()
        var accepting = true; var focused = true; var live = false // 旧会话已失效
        val sent = mutableListOf<String>()
        val callback = HiLinkaRemoteKeyboard.keyEventEmitter({ accepting }, { focused }, { live }) { code, down, _, _ ->
            sent.add("$code:$down")
        }
        tracker.press(113, 59, 0)
        callback(59, true, false, 0)
        tracker.releaseAllActive { code, down, repeat, mods -> callback(code, down, repeat, mods) }
        assertEquals(emptyList<String>(), sent) // 旧会话的按下与释放都不得到达远端
        // 新会话由新 tracker + 新回调承接,旧表无法泄漏进来:
        val newTracker = HardwareKeyTracker()
        val newSent = mutableListOf<String>()
        val newCallback = HiLinkaRemoteKeyboard.keyEventEmitter({ true }, { true }, { true }) { code, down, _, _ -> newSent.add("$code:$down") }
        newTracker.press(113, 59, 0)
        newCallback(59, true, false, 0)
        assertEquals(listOf("59:true"), newSent)
    }
}
