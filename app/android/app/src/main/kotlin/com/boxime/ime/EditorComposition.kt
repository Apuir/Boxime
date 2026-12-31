package com.boxime.ime

/** Tracks the composing region owned by the current InputConnection. */
internal class EditorComposition {
    private var pending = false
    private var sawSpan = false

    fun preview(nonEmpty: Boolean) {
        pending = nonEmpty
        if (!pending) sawSpan = false
    }

    fun reset() = preview(false)

    fun lostOnRestart(leftContext: String) = pending && leftContext.isEmpty()

    fun endedExternally(
        oldEnd: Int, start: Int, end: Int, spanStart: Int, spanEnd: Int,
    ): Boolean {
        if (spanStart >= 0 && spanEnd > spanStart) {
            sawSpan = pending
            return start !in spanStart..spanEnd || end !in spanStart..spanEnd
        }
        // Some chat editors never report a span. Their send button only moves
        // the cursor to zero, often restoring exactly the previous context.
        return pending && (sawSpan || (oldEnd > 0 && start == 0 && end == 0))
    }
}
