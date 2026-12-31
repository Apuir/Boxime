package com.boxime.ime

import org.junit.Assert.*
import org.junit.Test

class ClipboardPolicyTest {
    private val policy = ClipboardPolicy()

    @Test fun untrustedAgeRequiresALiveCopyAndNeverExtendsOnRefresh() {
        assertNull(policy.inspect("abc", 0, false, false, 10000).shortcut)
        val copy = policy.inspect("abc", 0, true, false, 10000)
        assertTrue(copy.saveToHistory)
        assertEquals("abc", copy.shortcut?.get("text"))
        assertEquals(copy, policy.inspect("abc", 0, false, false, 11500))
        assertNull(policy.inspect("abc", 0, false, false, 130000).shortcut)
        assertNull(policy.inspect("abc", 5000, false, false, 130000).shortcut)
    }

    @Test fun largeClipsUseSystemPasteRatherThanATruncatedHistoryEntry() {
        val value = "a".repeat(ClipboardPolicy.MAX_ITEM_CHARS + 1)
        val copy = policy.inspect(value, 1200, true, true, 1300)
        assertFalse(copy.saveToHistory)
        assertEquals(true, copy.shortcut?.get("system_paste"))
        assertNotEquals(value, copy.shortcut?.get("text"))
    }

    @Test fun otpFallbackIsVolatileAndRequiresOptInToExtract() {
        val text = "【示例】验证码：076 123，请勿泄露"
        val copy = policy.inspect(text, 1200, true, true, 1300)
        assertEquals("076123", copy.shortcut?.get("text"))
        assertEquals(true, copy.shortcut?.get("is_code"))
        assertFalse(copy.saveToHistory)
        assertFalse(policy.inspect("076123", 1200, false, true, 1400).saveToHistory)
        val disabled = policy.inspect(text, 1200, true, false, 1500)
        assertEquals(text, disabled.shortcut?.get("text"))
        assertFalse(disabled.saveToHistory)
        assertTrue(policy.inspect("123 Main St", 1200, true, true, 1400).saveToHistory)
    }
}
