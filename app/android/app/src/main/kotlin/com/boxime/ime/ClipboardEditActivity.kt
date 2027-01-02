package com.boxime.ime

import android.app.Activity
import android.content.res.ColorStateList
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Build
import android.os.Bundle
import android.text.Editable
import android.text.InputFilter
import android.text.InputType
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import kotlin.math.roundToInt

// An IME window cannot become its own InputConnection. A private dialog activity
// gives edits a separate target so they never reach the underlying chat.
class ClipboardEditActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        val item = BoximeClipboardStore.findItem(intent.getStringExtra("id").orEmpty())
            ?: return finish()
        val palette = intent.getBundleExtra("palette") ?: return finish()
        val density = resources.displayMetrics.density
        fun dp(value: Int) = (value * density).roundToInt()
        val radius = palette.getFloat("corner_radius_dp") * density
        val ink = palette.getInt("key_text")
        val accent = palette.getInt("accent")
        val medium = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        fun surface(color: Int, corners: Float = radius) = GradientDrawable().apply {
            setColor(color)
            cornerRadius = corners
        }

        title = "编辑剪贴板"
        val heading = TextView(this).apply {
            text = title
            textSize = 18f
            typeface = medium
            setTextColor(ink)
        }
        val error = TextView(this).apply {
            visibility = View.GONE
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            setPadding(0, dp(6), 0, 0)
            setTextColor(ink)
            textSize = 14f
        }
        val input = EditText(this).apply {
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
            imeOptions = EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING or EditorInfo.IME_FLAG_NO_EXTRACT_UI
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
            minLines = 3
            maxLines = 6
            gravity = Gravity.TOP or Gravity.START
            textSize = 16f
            setTextColor(ink)
            highlightColor = (accent and 0x00ffffff) or 0x55000000
            backgroundTintList = null
            background = surface(palette.getInt("key_bg")).apply { setStroke(dp(2), accent) }
            if (Build.VERSION.SDK_INT >= 29) {
                textCursorDrawable = surface(accent).apply { setSize(dp(2), -1) }
            }
            setPadding(dp(14), dp(12), dp(14), dp(12))
            filters = arrayOf(InputFilter.LengthFilter(ClipboardPolicy.MAX_ITEM_CHARS))
            setText(item.text)
            setSelection(length())
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
                override fun afterTextChanged(s: Editable?) { error.visibility = View.GONE }
            })
        }

        fun action(label: String, fill: Int, foreground: Int, click: () -> Unit) = Button(this).apply {
            text = label
            isAllCaps = false
            typeface = medium
            textSize = 15f
            minHeight = dp(48)
            setTextColor(foreground)
            stateListAnimator = null
            backgroundTintList = null
            background = RippleDrawable(
                ColorStateList.valueOf(palette.getInt("key_pressed")), surface(fill), null,
            )
            setPadding(dp(8), dp(8), dp(8), dp(8))
            setOnClickListener { click() }
        }
        val cancel = action("取消", palette.getInt("function_key_bg"), ink) { finish() }
        val save = action("保存", accent, palette.getInt("accent_text")) {
            val value = input.text.toString()
            val message = when {
                value.isBlank() -> "内容不能为空"
                BoximeClipboardStore.edit(item.id, item.text, value, "editor") == null ->
                    "记录已变更，请重新打开"
                else -> null
            }
            if (message == null) {
                finish()
            } else {
                error.text = message
                error.visibility = View.VISIBLE
            }
        }
        val actions = LinearLayout(this).apply {
            setPadding(0, dp(16), 0, 0)
            addView(cancel, LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f))
            addView(save, LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f).apply {
                marginStart = dp(10)
            })
        }
        val body = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            val pad = dp(18)
            setPadding(pad, pad, pad, pad)
            addView(heading, MATCH_PARENT, WRAP_CONTENT)
            addView(input, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply {
                topMargin = dp(14)
            })
            addView(error, MATCH_PARENT, WRAP_CONTENT)
            addView(actions, MATCH_PARENT, WRAP_CONTENT)
        }
        setContentView(ScrollView(this).apply {
            background = surface(palette.getInt("keyboard_bg"), radius + dp(8))
            clipToOutline = true
            addView(body, MATCH_PARENT, WRAP_CONTENT)
        })
        window.setLayout(dp((resources.configuration.screenWidthDp - 32).coerceIn(1, 440)), WRAP_CONTENT)
        input.requestFocus()
    }
}
