package com.boxime.ime

import org.junit.Assert.*
import org.junit.Test

class VoiceWindowTest {
    private val window = VoiceWindow()

    @Test fun hiddenOrPasswordWindowCannotStartEvenWhenPreviouslyAllowed() {
        assertFalse(window.permits(null))
        assertFalse(window.update(visible = false, allowed = true))
        assertFalse(window.update(visible = true, allowed = false))
        assertTrue(window.update(visible = true, allowed = true))
        val approved = window.token
        assertTrue(window.permits(approved))
        assertTrue(window.update(visible = true, allowed = false))
        assertFalse(window.permits(approved))
        assertFalse(window.permits(null))
    }

    @Test fun newFieldInvalidatesInFlightStartAndReusedKeyboardNeedsFreshRequest() {
        window.update(true, true)
        val first = window.token
        assertFalse(window.update(true, true))
        assertTrue(window.permits(first))
        assertTrue(window.update(true, true, reset = true))
        val second = window.token
        assertFalse(window.permits(first))
        assertTrue(window.permits(second))
        assertTrue(window.update(false, true))
        assertFalse(window.permits(second))
        window.update(true, true)
        assertFalse(window.permits(second))
        assertTrue(window.permits(window.token))
    }
}
