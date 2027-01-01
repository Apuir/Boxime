package com.boxime.ime

import org.junit.Assert.*
import org.junit.Test

class ClipboardWriteTest {
    @Test fun answersOnlyAfterWriteReturns() {
        var calls = 0
        assertTrue(writeClipboard { calls++ })
        assertEquals(1, calls)
        assertFalse(writeClipboard { throw SecurityException("clipboard unavailable") })
        assertFalse(writeClipboard { throw IllegalStateException("application inactive") })
    }
}
