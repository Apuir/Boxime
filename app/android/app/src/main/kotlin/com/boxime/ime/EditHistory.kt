package com.boxime.ime

internal data class ImeEditOp(
    val deleted: String,
    val deletedAfter: String,
    val inserted: String,
    val timestampMs: Long,
) {
    fun change(redo: Boolean): HistoryChange =
        if (redo) HistoryChange(deleted, deletedAfter, inserted, "")
        else HistoryChange(inserted, "", deleted, deletedAfter)
}

/** All offsets are UTF-16, including the position restored after undoing a field clear. */
internal data class HistoryChange(
    val before: String,
    val after: String,
    val insertBefore: String,
    val insertAfter: String,
) {
    fun apply(
        cursor: Int,
        replace: (start: Int, end: Int, expected: String, replacement: String) -> Boolean,
        move: (Int) -> Boolean,
    ): Boolean {
        if (cursor < before.length || cursor > Int.MAX_VALUE - after.length) return false
        val start = cursor - before.length
        if (start > Int.MAX_VALUE - insertBefore.length) return false
        if (!replace(start, cursor + after.length, before + after, insertBefore + insertAfter)) return false
        return insertAfter.isEmpty() || move(start + insertBefore.length)
    }
}

internal class EditCursor {
    private var position = -1
    private var context: String? = null
    var invalid = false
        private set

    fun observe(start: Int, end: Int, left: String?) {
        if (invalid) return
        if (start < 0 || start != end || left == null ||
            (position >= 0 && (position != end || context != left))) {
            invalid = true
            context = null
            return
        }
        position = end
        context = left
    }

    fun matches(offset: Int?, start: Int?, end: Int?, left: String?): Boolean =
        !invalid && position >= 0 && offset == 0 && start == position && end == position &&
            left != null && left == context
}
