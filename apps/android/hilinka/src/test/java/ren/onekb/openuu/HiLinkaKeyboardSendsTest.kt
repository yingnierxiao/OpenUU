package ren.onekb.openuu

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** 生产发送链路回归:会话清理期间的按键抬起与文本提交发向创建时冻结的原生句柄,
 *  不发给已清零的 0,也不泄漏到后继会话句柄。链路组件(状态机/门控/绑定/生命周期)均为生产实现。 */
class HiLinkaKeyboardSendsTest {
    private val handles = mutableListOf<Long>()
    private val events = mutableListOf<String>()

    private fun sendsFor(handle: Long) = HiLinkaKeyboardSends(handle, 7,
        { h, _, _ -> handles.add(h); events.add("text"); true },
        { h, _, code, down, _, _ -> handles.add(h); events.add("$code:$down"); true },
        {}, {})

    @Test fun teardownReleasesGoToFrozenOriginalHandle() {
        val tracker = HardwareKeyTracker()
        val lifecycle = RemoteSessionLifecycle()
        val original = 0x1111L
        lifecycle.viewer = original // connect 创建出站会话
        val sends = sendsFor(original)
        // 键盘 gate:生产 keyEventEmitter;清理释放期 valid 仍成立(connected/expires/windows 未复位)
        val callback = HiLinkaRemoteKeyboard.keyEventEmitter({ true }, { true }, { true }) { code, down, repeat, mods ->
            sends.keyEvent(code, down, repeat, mods)
        }
        tracker.press(113, 59, 0)
        callback(59, true, false, 0)
        assertEquals(listOf(original), handles) // 按下发向原句柄
        // 会话清理:先认领会话句柄(生命周期 viewer 清零),再释放键盘——抬起必须发向冻结的原句柄
        val claimed = lifecycle.claimSession()
        assertEquals(original, claimed)
        tracker.releaseAllActive { code, down, repeat, mods -> callback(code, down, repeat, mods) }
        assertEquals(listOf(original, original), handles) // 抬起发向原句柄,绝不是 0
        assertEquals(listOf("59:true", "59:false"), events)
        // 重入释放:表已空,不再产生事件
        tracker.releaseAllActive { code, down, repeat, mods -> callback(code, down, repeat, mods) }
        assertEquals(listOf(original, original), handles)
    }

    @Test fun releasesAndTextNeverLeakIntoNewSessionHandle() {
        val lifecycle = RemoteSessionLifecycle()
        val original = 0x1111L
        lifecycle.viewer = original
        val oldSends = sendsFor(original)
        val oldTracker = HardwareKeyTracker()
        val oldCallback = HiLinkaRemoteKeyboard.keyEventEmitter({ true }, { true }, { true }) { code, down, repeat, mods ->
            oldSends.keyEvent(code, down, repeat, mods)
        }
        oldTracker.press(113, 59, 0)
        oldCallback(59, true, false, 0)
        lifecycle.claimSession() // 旧会话被认领清零
        // 后继会话:新句柄、新状态机、新绑定
        val next = 0x2222L
        lifecycle.viewer = next
        val nextSends = sendsFor(next)
        val nextTracker = HardwareKeyTracker()
        val nextCallback = HiLinkaRemoteKeyboard.keyEventEmitter({ true }, { true }, { true }) { code, down, repeat, mods ->
            nextSends.keyEvent(code, down, repeat, mods)
        }
        // 旧绑定即使被误触,也只发向原句柄;新会话按键只发向新句柄
        oldTracker.releaseAllActive { code, down, repeat, mods -> oldCallback(code, down, repeat, mods) }
        oldSends.textCommit("残留")
        nextTracker.press(113, 59, 0)
        nextCallback(59, true, false, 0)
        assertEquals(listOf(original, original, original, next), handles) // 旧抬起/文本→原句柄;新按下→新句柄
        assertEquals(next, lifecycle.claimSession()) // 新会话句柄由新会话认领
    }

    @Test fun textCommitUsesFrozenHandleAfterClaim() {
        val lifecycle = RemoteSessionLifecycle()
        val original = 0x3333L
        lifecycle.viewer = original
        val sends = sendsFor(original)
        lifecycle.claimSession() // 句柄清零后文本提交仍发向冻结句柄
        sends.textCommit("你好")
        assertEquals(listOf(original), handles)
        assertEquals(listOf("text"), events)
    }
}