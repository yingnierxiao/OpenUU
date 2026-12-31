package ren.onekb.openuu

import org.junit.Assert.*
import org.junit.Test

/** 异常消息可能包含密码或存储记录，阶段诊断必须丢弃消息和堆栈正文。 */
class HiLinkaCredentialDiagnosticTest {
    @Test fun failureDoesNotIncludeExceptionMessages() {
        val result=HiLinkaCredentialDiagnostic.failure("decrypt",IllegalStateException("test-password",IllegalArgumentException("test-ciphertext")))
        assertTrue(result.contains("stage=decrypt"))
        assertTrue(result.contains("IllegalStateException"))
        assertTrue(result.contains("IllegalArgumentException"))
        assertFalse(result.contains("test-password"))
        assertFalse(result.contains("test-ciphertext"))
    }
}
