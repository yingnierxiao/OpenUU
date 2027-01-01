package ren.onekb.openuu

import org.junit.Assert.assertEquals
import org.junit.Test

/** 确认文本与控制键有序分流，不能重复发送回车或拆坏中文和 Emoji。 */
class HiLinkaImeBufferTest {
    @Test fun unicodeAndEmojiStayInOneTextCommit() {
        val events=mutableListOf<String>()
        HiLinkaImeBuffer().send("你好👩‍💻",{events.add("text:$it")},{events.add("key:$it")})
        assertEquals(listOf("text:你好👩‍💻"),events)
    }
    @Test fun crlfIsOneReturnAndTextKeepsItsOrder() {
        val events=mutableListOf<String>()
        HiLinkaImeBuffer().send("abc\r\ndef\tghi\b",{events.add("text:$it")},{events.add("key:$it")})
        assertEquals(listOf("text:abc","key:36","text:def","key:48","text:ghi","key:51"),events)
    }
    @Test fun plainTextDoesNotSynthesizePhysicalKeys() {
        val events=mutableListOf<String>()
        HiLinkaImeBuffer().send("() hello 123",{events.add(it)},{error("unexpected physical key")})
        assertEquals(listOf("() hello 123"),events)
    }
}
