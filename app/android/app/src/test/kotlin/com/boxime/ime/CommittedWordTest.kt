package com.boxime.ime

import org.junit.Assert.*
import org.junit.Test

class CommittedWordTest {
    @Test fun requiresSuccessfulAnchorAndIdenticalCursorTextAndGeneration() {
        val word = CommittedWord(5, "你好", 10)
        assertNull(word.range(5, 11, 3, 3, "我你好"))
        assertTrue(word.acknowledge(3, "我你好"))
        assertEquals(1..2, word.range(5, 11, 3, 3, "我你好"))
        assertNull(word.range(4, 11, 3, 3, "我你好"))
        assertNull(word.range(5, 11, 3, 3, "他你好"))
        assertNull(word.range(5, 11, 3, 3, "我拟好"))
        assertNull(word.range(5, 11, 2, 3, "我你好"))
        assertNull(word.range(5, 30011, 3, 3, "我你好"))
        assertFalse(word.acknowledge(2, "我你"))
        assertFalse(word.acknowledge(3, "我你好"))
        assertNull(word.range(5, 12, 3, 3, "我你好"))
    }

    @Test fun supplementaryCharactersUseHostUtf16Offsets() {
        val word = CommittedWord(9, "𠮷野", 0)
        assertTrue(word.acknowledge(5, "前缀𠮷野"))
        assertEquals(2..4, word.range(9, 20, 5, 5, "前缀𠮷野"))
    }
}
