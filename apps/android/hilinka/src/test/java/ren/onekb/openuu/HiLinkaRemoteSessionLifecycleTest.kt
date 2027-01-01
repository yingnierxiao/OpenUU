package ren.onekb.openuu

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 真机刷屏回归:未配置空闲 tick 不得产生 connect.closed;真实会话结束恰好记录一次。
 *  测试只驱动生产状态机方法(shouldInvalidate/invalidate/claimSession),与 tick/invalidate 的调用序一致。 */
class HiLinkaRemoteSessionLifecycleTest {
    @Test fun idleUnconfiguredTickNeverCloses() {
        val lifecycle = RemoteSessionLifecycle() // 未配置:无会话、无租约
        var closed = 0
        val now = 1_800_000_000L
        repeat(1000) { // 生产 tick 每秒一次的完整序列(约 16 分钟)
            if (lifecycle.shouldInvalidate(now)) lifecycle.invalidate { closed++ }
        }
        assertEquals(0, closed) // 未配置空闲 tick 无 closed
        assertFalse(lifecycle.shouldInvalidate(now))
        assertNull(lifecycle.claimSession()) // 空闲清理幂等:无句柄可认领
    }

    @Test fun realSessionCloseIsRecordedExactlyOnce() {
        val lifecycle = RemoteSessionLifecycle()
        var closed = 0
        val now = 1_000_000L
        lifecycle.viewer = 42 // connect 创建出站会话
        lifecycle.leaseExpires = now + 60
        // 租约有效期内不得误断
        assertFalse(lifecycle.shouldInvalidate(now))
        // 租约到期:tick 触发失效,真实会话关闭恰好一次
        assertTrue(lifecycle.shouldInvalidate(now + 61))
        assertTrue(lifecycle.invalidate { closed++ })
        assertEquals(1, closed)
        // 后续 tick 与重复断开:幂等,不再产生 closed
        assertFalse(lifecycle.shouldInvalidate(now + 62))
        assertFalse(lifecycle.invalidate { closed++ })
        assertNull(lifecycle.claimSession())
        assertEquals(1, closed)
    }

    @Test fun configuredLeaseExpiryWithoutSessionCleansOnceSilently() {
        val lifecycle = RemoteSessionLifecycle()
        var closed = 0
        lifecycle.leaseExpires = 500 // 已配置但未建立会话
        assertTrue(lifecycle.shouldInvalidate(600))
        assertTrue(lifecycle.invalidate { closed++ })
        assertEquals(0, closed) // 无会话:不记录 closed,只清租约
        assertFalse(lifecycle.shouldInvalidate(600)) // 租约已清零,后续 tick 空闲
        assertNull(lifecycle.claimSession())
    }

    @Test fun claimSessionGrantsTheHandleExactlyOnce() {
        val lifecycle = RemoteSessionLifecycle()
        lifecycle.viewer = 7
        assertEquals(7L, lifecycle.claimSession())
        assertEquals(0L, lifecycle.viewer) // 句柄已认领,重复清理拿不到
        assertNull(lifecycle.claimSession())
    }

    @Test fun liveSessionWithValidLeaseIsNotInvalidated() {
        val lifecycle = RemoteSessionLifecycle()
        lifecycle.viewer = 1
        lifecycle.leaseExpires = 2_000
        assertFalse(lifecycle.shouldInvalidate(1_500)) // 会话存活且租约有效:不得误断
        assertTrue(lifecycle.shouldInvalidate(2_000)) // 到期瞬间
    }
}