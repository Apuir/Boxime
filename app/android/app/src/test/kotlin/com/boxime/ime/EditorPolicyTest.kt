package com.boxime.ime

import android.text.InputType as T
import android.view.inputmethod.EditorInfo as E
import org.junit.Assert.*
import org.junit.Test

class EditorPolicyTest {
    @Test fun passwordsAreClassSpecific() {
        for (variation in listOf(T.TYPE_TEXT_VARIATION_PASSWORD,
            T.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD, T.TYPE_TEXT_VARIATION_WEB_PASSWORD)) {
            val policy = EditorPolicy.resolve(T.TYPE_CLASS_TEXT or variation, E.IME_ACTION_SEND, "")
            assertTrue(policy.password && policy.noLearning)
            assertEquals("ascii", policy.layout)
        }
        val pin = EditorPolicy.resolve(T.TYPE_CLASS_NUMBER or T.TYPE_NUMBER_VARIATION_PASSWORD, 0, "")
        assertTrue(pin.password && pin.noLearning)
        assertEquals("number", pin.layout)
        assertFalse(EditorPolicy.resolve(T.TYPE_CLASS_TEXT or T.TYPE_TEXT_VARIATION_URI, 0, "").password)
    }

    @Test fun fieldHintsAndFlags() {
        fun policy(type: Int, hint: String = "") = EditorPolicy.resolve(type, 0, hint)
        assertEquals("phone", policy(T.TYPE_CLASS_PHONE).layout)
        assertEquals("identity", policy(T.TYPE_CLASS_TEXT, "身份证号").layout)
        assertEquals("otp", policy(T.TYPE_CLASS_NUMBER, "短信验证码").layout)
        assertTrue(policy(T.TYPE_CLASS_NUMBER, "输入金额").decimal)
        assertEquals("email", policy(T.TYPE_CLASS_TEXT or T.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS).layout)
        assertEquals("url", policy(T.TYPE_CLASS_TEXT or T.TYPE_TEXT_VARIATION_URI).layout)
        val signed = policy(T.TYPE_CLASS_NUMBER or T.TYPE_NUMBER_FLAG_SIGNED or T.TYPE_NUMBER_FLAG_DECIMAL)
        assertTrue(signed.signed && signed.decimal)
        assertFalse(policy(T.TYPE_CLASS_NUMBER).decimal)
        val incognito = EditorPolicy.resolve(T.TYPE_CLASS_TEXT, E.IME_FLAG_NO_PERSONALIZED_LEARNING, "")
        assertTrue(incognito.noLearning && !incognito.password)
        for (action in listOf(E.IME_ACTION_SEARCH, E.IME_ACTION_SEND, E.IME_FLAG_NO_ENTER_ACTION)) {
            assertFalse(EditorPolicy.resolve(T.TYPE_CLASS_TEXT or T.TYPE_TEXT_FLAG_MULTI_LINE, action, "").noLearning)
        }
    }
}
