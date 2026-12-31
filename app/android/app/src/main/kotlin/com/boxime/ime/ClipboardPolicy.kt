package com.boxime.ime

internal class ClipboardPolicy {
    companion object {
        const val MAX_ITEM_CHARS = 8192
    }

    data class Decision(
        val saveToHistory: Boolean,
        val shortcut: Map<String, Any>?,
    )

    private var observedAt = 0L
    private var observedHash = 0

    fun inspect(
        text: String,
        timestamp: Long,
        fromListener: Boolean,
        extractCodes: Boolean,
        now: Long,
    ): Decision {
        // An untimestamped clip at startup might be days old. Require a live
        // copy event before suggesting it, and do not renew it on keyboard show.
        if (timestamp <= 0 && fromListener) {
            observedAt = now
            observedHash = text.hashCode()
        }
        val copiedAt = when {
            timestamp > 0 -> timestamp
            observedHash == text.hashCode() -> observedAt
            else -> 0L
        }
        val fresh = copiedAt > 0 && now - copiedAt in 0L until 120_000L
        // Keep long clips out of the history file and platform channel. Ask the
        // host to paste directly so the preview limit never truncates its input.
        if (text.length > MAX_ITEM_CHARS) {
            val preview = if (fresh) mapOf(
                "text" to "长文本（${text.length} 字符）",
                "copied_at_ms" to copiedAt,
                "system_paste" to true,
            ) else null
            return Decision(false, preview)
        }
        val detected = VerificationCode.extract(text)?.first
        val code = if (extractCodes) detected ?: text.trim().takeIf {
            it.length in 4..8 && it.all(Char::isDigit)
        } else null
        val shortcut = if (fresh) {
            mapOf("text" to (code ?: text), "copied_at_ms" to copiedAt, "is_code" to (code != null))
        } else null
        return Decision(saveToHistory = detected == null && code == null, shortcut = shortcut)
    }
}
