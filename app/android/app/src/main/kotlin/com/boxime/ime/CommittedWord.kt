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

    fun range(generation: Long, now: Long, start: Int, stop: Int, left: String): IntRange? {
        if (!valid || end < 0 || generation != this.generation || now - committedAt !in 0..30_000 ||
            start != end || stop != end || left != context) return null
        return (end - text.length) until end
    }
}
