package com.boxime.ime

import org.junit.Assert.*
import org.junit.Test

class EditHistoryTest {
    @Test fun acceptsOnlyAcknowledgedCaretAndInvalidatesMovementEvenWhenReturning() {
        val cursor = EditCursor()
        assertFalse(cursor.matches(0, 3, 3, "你好啊"))
        cursor.observe(3, 3, "你好啊")
        assertTrue(cursor.matches(0, 3, 3, "你好啊"))
        assertFalse(cursor.matches(0, 3, 3, null))
        assertFalse(cursor.matches(0, 3, 3, "您好啊"))
        assertFalse(cursor.matches(0, 2, 3, "你好啊"))
        assertFalse(cursor.matches(1, 3, 3, "你好啊"))
        cursor.observe(2, 2, "你好")
        cursor.observe(3, 3, "你好啊")
        assertFalse(cursor.matches(0, 3, 3, "你好啊"))
        assertTrue(cursor.invalid)
    }

    @Test fun selectionOrChangedContextInvalidatesHistory() {
        for ((start, end, left) in listOf(Triple(2, 3, "你好"), Triple(3, 3, "我好啊"), Triple(-1, -1, null))) {
            val cursor = EditCursor()
            cursor.observe(3, 3, "你好啊")
            cursor.observe(start, end, left)
            assertTrue(cursor.invalid)
        }
    }

    @Test fun splitFieldClearRestoresUtf16CaretAndCanBeRedone() {
        val op = ImeEditOp("𠮷野", "你好", "", 1)
        var caret = -1
        assertTrue(op.change(false).apply(0, { start, end, old, new ->
            start == 0 && end == 0 && old.isEmpty() && new == "𠮷野你好"
        }, { caret = it; true }))
        assertEquals(3, caret)
        assertTrue(op.change(true).apply(caret, { start, end, old, new ->
            start == 0 && end == 5 && old == "𠮷野你好" && new.isEmpty()
        }, { error("no movement needed") }))
    }

    @Test fun editorRejectionNeverTriggersAnotherWriteOrAnOlderOperation() {
        val op = ImeEditOp(" ", "", "。", 0)
        var calls = 0
        val rejected = op.change(false).apply(4, { start, end, old, new ->
            calls++
            assertEquals(3, start)
            assertEquals(4, end)
            assertEquals("。", old)
            assertEquals(" ", new)
            false
        }, { error("rejected replacement must not move caret") })
        assertFalse(rejected)
        assertEquals(1, calls)
        assertFalse(op.change(true).apply(0, { _, _, _, _ -> error("negative range") }, { true }))
    }
}
