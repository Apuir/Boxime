package com.boxime.ime

import android.app.Activity
import android.os.Bundle
import android.text.InputFilter
import android.text.InputType
import android.view.Gravity
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout

// An IME window cannot become its own InputConnection. A private dialog activity
// gives edits a separate target so they never reach the underlying chat.
class ClipboardEditActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val item = BoximeClipboardStore.findItem(intent.getStringExtra("id").orEmpty())
            ?: return finish()
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        title = "编辑剪贴板"
        val pad = (16 * resources.displayMetrics.density).toInt()
        val input = EditText(this).apply {
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
            imeOptions = EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING or EditorInfo.IME_FLAG_NO_EXTRACT_UI
            minLines = 2
            maxLines = 6
            gravity = Gravity.TOP or Gravity.START
            filters = arrayOf(InputFilter.LengthFilter(ClipboardPolicy.MAX_ITEM_CHARS))
            setText(item.text)
            setSelection(length())
        }
        val actions = LinearLayout(this).apply {
            gravity = Gravity.END
            addView(Button(context).apply {
                text = "取消"
                setOnClickListener { finish() }
            })
            addView(Button(context).apply {
                text = "保存"
                setOnClickListener {
                    val value = input.text.toString()
                    if (value.isBlank()) {
                        input.error = "内容不能为空"
                    } else if (BoximeClipboardStore.edit(item.id, item.text, value, "editor") == null) {
                        input.error = "记录已变更，请重新打开"
                    } else {
                        finish()
                    }
                }
            })
        }
        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(pad, pad, pad, pad)
            addView(input, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT, 1f))
            addView(actions, MATCH_PARENT, WRAP_CONTENT)
        })
        input.requestFocus()
    }
}
