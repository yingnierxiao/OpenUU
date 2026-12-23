package ren.onekb.openuu

import org.junit.Assert.*
import org.junit.Test

class HiLinkaRemoteFrameGateTest {
    @Test fun overflowWaitsForReferenceUntilKeyframe() {
        val gate=HiLinkaRemoteFrameGate(2)
        assertTrue(gate.acquire(1,1))
        assertTrue(gate.acquire(1,0))
        assertFalse(gate.acquire(1,0))
        gate.release();gate.release()
        assertEquals(setOf(1),gate.takeRequests())
        repeat(20){assertFalse(gate.acquire(1,0))}
        assertTrue(gate.acquire(1,1));gate.release()
        assertTrue(gate.acquire(1,0));gate.release()
    }
    @Test fun recoveryIsIsolatedPerWindowAndPerConnection() {
        val gate=HiLinkaRemoteFrameGate(1)
        assertTrue(gate.acquire(1,1))
        assertFalse(gate.acquire(2,0))
        gate.release()
        assertTrue(gate.acquire(1,0));gate.release()
        assertFalse(gate.acquire(2,0))
        val replacement=HiLinkaRemoteFrameGate(1)
        assertTrue(replacement.acquire(2,1));replacement.release()
        assertTrue(replacement.takeRequests().isEmpty())
        assertEquals(setOf(2),gate.takeRequests())
    }
}
