package com.boxime.ime

/** Created only for a successful candidate or space commit in a normal session. */
internal class CommittedWord(
    val generation: Long,
    val text: String,
    private val committedAt: Long,
) {
    private var end = -1
    private var context: String? = null
    private var valid = true

    // The first cursor acknowledgement anchors the exact range. Moving away
    // and back must not enable a second edit of a coincidentally identical word.
    fun acknowledge(cursor: Int, left: String): Boolean {
        if (!valid || cursor < text.length || !left.endsWith(text) ||
            (end != -1 && (end != cursor || context != left))) {
            valid = false
            return false
        }
        end = cursor
        context = left
        return true
    }

    fun precedesSecondSpace(nextGeneration: Long, now: Long): Boolean =
        valid && text == " " && generation + 1 == nextGeneration &&
            now - committedAt in 0..360 && context?.dropLast(1)?.lastOrNull()?.isLetterOrDigit() == true

    // A null selected text can mean that the editor doesn't support the query.
    // Require positive evidence that the original caret has been restored.
    fun matchesCursor(offset: Int?, start: Int?, stop: Int?, left: String): Boolean =
        valid && end >= 0 && offset == 0 && start == end && stop == end && left == context

    fun range(generation: Long, now: Long, start: Int, stop: Int, left: String, offset: Int = 0): IntRange? {
        if (generation != this.generation || now - committedAt !in 0..30_000 ||
            !matchesCursor(offset, start, stop, left)) return null
        return (end - text.length) until end
    }
}
