package com.boxime.ime

import android.text.InputType as T
import android.view.inputmethod.EditorInfo

internal data class EditorPolicy(
    val password: Boolean,
    val noLearning: Boolean,
    val layout: String,
    val decimal: Boolean = false,
    val signed: Boolean = false,
) {
    fun payload() = mapOf(
        "password" to password, "noLearning" to noLearning, "layout" to layout,
        "decimal" to decimal, "signed" to signed,
    )

    companion object {
        fun resolve(type: Int, options: Int, hint: String): EditorPolicy {
            val cls = type and T.TYPE_MASK_CLASS
            val variation = type and T.TYPE_MASK_VARIATION
            val number = cls == T.TYPE_CLASS_NUMBER
            val text = cls == T.TYPE_CLASS_TEXT
            val password = (number && variation == T.TYPE_NUMBER_VARIATION_PASSWORD) ||
                (text && variation in listOf(T.TYPE_TEXT_VARIATION_PASSWORD,
                    T.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD, T.TYPE_TEXT_VARIATION_WEB_PASSWORD))
            val layout = when {
                password -> if (number) "number" else "ascii"
                cls == T.TYPE_CLASS_PHONE -> "phone"
                text && variation in listOf(T.TYPE_TEXT_VARIATION_EMAIL_ADDRESS,
                    T.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS) -> "email"
                text && variation == T.TYPE_TEXT_VARIATION_URI -> "url"
                hint.contains("身份证") -> "identity"
                hint.contains("验证码") || hint.contains("动态码") ||
                    hint.contains("one-time code", ignoreCase = true) -> "otp"
                hint.contains("金额") || hint.contains("价格") -> "amount"
                number || cls == T.TYPE_CLASS_DATETIME -> "number"
                options and EditorInfo.IME_FLAG_FORCE_ASCII != 0 -> "ascii"
                else -> "text"
            }
            val sensitive = password || layout != "text" || type == T.TYPE_NULL ||
                options and EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING != 0 ||
                (text && type and T.TYPE_TEXT_FLAG_NO_SUGGESTIONS != 0)
            return EditorPolicy(password, sensitive, layout,
                layout == "amount" || (number && type and T.TYPE_NUMBER_FLAG_DECIMAL != 0),
                number && type and T.TYPE_NUMBER_FLAG_SIGNED != 0)
        }
    }
}
