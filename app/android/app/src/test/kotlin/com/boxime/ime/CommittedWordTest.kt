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

class DoubleSpaceTest {
    @Test fun failedPeriodCanAppendOnlyAtTheConfirmedOriginalCaret() {
        val space = CommittedWord(10, " ", 0)
        assertFalse(space.matchesCursor(0, 3, 3, "你好 "))
        assertTrue(space.acknowledge(3, "你好 "))
        assertFalse(space.matchesCursor(null, null, null, "你好 "))
        assertFalse(space.matchesCursor(1, 3, 3, "你好 "))
        assertFalse(space.matchesCursor(0, 2, 3, "你好 "))
        assertFalse(space.matchesCursor(0, 3, 4, "你好 "))
        assertFalse(space.matchesCursor(0, 3, 3, "您好 "))
        assertFalse(space.matchesCursor(0, 4, 4, "你好 "))
        assertTrue(space.matchesCursor(0, 3, 3, "你好 "))
        assertNull(space.range(10, 250, 3, 3, "你好 ", 1))
    }

    @Test fun requiresLetterDeadlineAndConsecutiveGeneration() {
        val space = CommittedWord(10, " ", 0)
        assertFalse(space.precedesSecondSpace(11, 300))
        space.acknowledge(3, "你好 ")
        assertTrue(space.precedesSecondSpace(11, 300))
        assertFalse(space.precedesSecondSpace(12, 300))
        assertFalse(space.precedesSecondSpace(11, 361))
        val previous = CommittedWord(10, " ", 0)
        previous.acknowledge(3, "好。 ")
        assertFalse(previous.precedesSecondSpace(11, 200))
    }
}
