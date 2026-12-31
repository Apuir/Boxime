package com.boxime.ime

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class EditorCompositionTest {
    @Test fun sendCanRemoveTheSpanWithoutChangingTheOriginalContext() {
        val state = EditorComposition()
        state.preview(true)
        assertFalse(state.endedExternally(0, 5, 5, 0, 5))
        assertTrue(state.endedExternally(5, 0, 0, -1, -1))
        assertTrue(state.endedExternally(5, 5, 5, -1, -1))
        state.reset()
        assertFalse(state.endedExternally(5, 0, 0, -1, -1))
    }

    @Test fun editorsWithoutSpansCanTypeUntilTheFieldIsCleared() {
        val state = EditorComposition()
        state.preview(true)
        assertFalse(state.endedExternally(1, 2, 2, -1, -1))
        assertFalse(state.lostOnRestart("hi"))
        assertTrue(state.lostOnRestart(""))
        assertTrue(state.endedExternally(2, 0, 0, -1, -1))
        state.preview(false)
        assertFalse(state.lostOnRestart(""))
    }
}
