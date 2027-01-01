package ren.onekb.openuu

import org.junit.Assert.assertEquals
import org.junit.Assert.assertArrayEquals
import org.junit.Test

/** 只用虚构文本验证短密码、Unicode、边界空格和不变性，不读取设备保存的密码。 */
class HiLinkaSecretMaskTest {
    @Test fun middleIsHiddenWithoutMutatingInput() {
        val bytes = "sample42".toByteArray()
        val copy = bytes.copyOf()
        assertEquals("s••••••2", HiLinkaSecretMask.format(bytes))
        assertArrayEquals(copy, bytes)
    }
    @Test fun shortValuesNeverRevealEntireSecret() {
        for (value in listOf("", "a", "ab", "abc"))
            assertEquals("•".repeat(value.length), HiLinkaSecretMask.format(value.toByteArray()))
    }
    @Test fun unicodeUsesCodePoints() {
        assertEquals("😀••尾", HiLinkaSecretMask.format("😀中文尾".toByteArray()))
    }
    @Test fun boundarySpacesRemainDetectable() {
        assertEquals("␠••••␠", HiLinkaSecretMask.format(" test ".toByteArray()))
    }
}
