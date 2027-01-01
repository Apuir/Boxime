package com.boxime.ime

/** Opening another field, even with identical flags, retires outstanding microphone requests. */
internal class VoiceWindow {
    @Volatile var token: Long? = null
        private set

    private var serial = 0L

    // Only the main thread changes window ownership. The decoder thread only reads it.
    fun update(visible: Boolean, allowed: Boolean, reset: Boolean = false): Boolean {
        val before = token
        token = when {
            !visible || !allowed -> null
            before == null || reset -> ++serial
            else -> before
        }
        return before != token
    }

    fun permits(request: Long?): Boolean = request != null && token == request
}
