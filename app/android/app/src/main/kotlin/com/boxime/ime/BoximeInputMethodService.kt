package com.boxime.ime

import android.graphics.Color
import android.graphics.SurfaceTexture
import android.inputmethodservice.InputMethodService
import android.os.Debug
import android.os.Process
import android.os.SystemClock
import android.util.Log
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.TextureView
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.ExtractedTextRequest
import android.view.inputmethod.InputMethodManager
import android.widget.FrameLayout
import io.flutter.embedding.android.FlutterTextureView
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread
import kotlin.math.roundToInt

class BoximeInputMethodService : InputMethodService() {
    private val engine by lazy {
        checkNotNull(FlutterEngineCache.getInstance().get(BoximeApplication.IME_ENGINE))
    }
    private lateinit var channel: MethodChannel
    private var keyboard: FlutterView? = null
    private var floating = false
    private var popupStart = 0L
    private var keyStart = 0L
    private var cold = true
    private val position = IntArray(2)

    override fun onCreate() {
        super.onCreate()
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, "com.boxime.ime/host")
        channel.setMethodCallHandler(::handleCall)
        window.window?.setBackgroundDrawableResource(android.R.color.transparent)
    }

    override fun onEvaluateFullscreenMode() = false

    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt()

    override fun onCreateInputView(): View {
        keyboard?.detachFromFlutterEngine()
        val texture = FlutterTextureView(this).apply { isOpaque = false }
        val view = FlutterView(this, texture)
        view.setBackgroundColor(Color.TRANSPARENT)
        // Keep Flutter's surface lifecycle while observing actual texture presentation.
        val delegate = checkNotNull(texture.surfaceTextureListener)
        texture.surfaceTextureListener = object : TextureView.SurfaceTextureListener by delegate {
            override fun onSurfaceTextureUpdated(surface: SurfaceTexture) {
                delegate.onSurfaceTextureUpdated(surface)
                if (popupStart == 0L) return
                val now = SystemClock.uptimeMillis()
                Log.i("BoximePerf", "popup_ms=${now - popupStart}")
                popupStart = 0
                if (cold) {
                    Log.i("BoximePerf", "cold_start_ms=${now - Process.getStartUptimeMillis()}")
                    cold = false
                }
                thread(name = "boxime-pss") {
                    val info = Debug.MemoryInfo()
                    Debug.getMemoryInfo(info)
                    Log.i("BoximePerf", "pss_kb=${info.totalPss}")
                }
            }
        }
        view.setOnTouchListener { _, event ->
            if (event.actionMasked == MotionEvent.ACTION_DOWN) keyStart = event.eventTime
            false
        }
        view.attachToFlutterEngine(engine)
        keyboard = view
        val config = resources.configuration
        floating = config.smallestScreenWidthDp >= 600
        // 28dp floating preedit + 52dp candidates + four 58dp rows + 40dp shortcuts.
        val height = dp(minOf(352, config.screenHeightDp * 2 / 3))
        val width = if (floating) dp(480) else FrameLayout.LayoutParams.MATCH_PARENT
        return FrameLayout(this).apply {
            addView(view, FrameLayout.LayoutParams(width, height, Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL).apply {
                if (floating) bottomMargin = dp(24)
            })
        }
    }

    override fun onComputeInsets(outInsets: Insets) {
        val view = keyboard
        if (view == null || view.height == 0) {
            super.onComputeInsets(outInsets)
            return
        }
        view.getLocationInWindow(position)
        val x = position[0]
        val y = position[1]
        val top = if (floating) view.rootView.height else y
        outInsets.contentTopInsets = top
        outInsets.visibleTopInsets = top
        outInsets.touchableInsets = Insets.TOUCHABLE_INSETS_REGION
        outInsets.touchableRegion.set(x, y, x + view.width, y + view.height)
    }

    override fun onStartInputView(info: EditorInfo?, restarting: Boolean) {
        popupStart = SystemClock.uptimeMillis()
        super.onStartInputView(info, restarting)
        engine.lifecycleChannel.appIsResumed()
        if (!restarting) channel.invokeMethod("resetSession", null)
    }

    override fun onFinishInputView(finishingInput: Boolean) {
        popupStart = 0
        keyStart = 0
        engine.lifecycleChannel.appIsPaused()
        super.onFinishInputView(finishingInput)
    }

    private fun handleCall(call: MethodCall, result: MethodChannel.Result) {
        val ic = currentInputConnection
        when (call.method) {
            "commitText" -> ic?.commitText(call.arguments as String, 1)
            "setComposingText" -> ic?.setComposingText(call.arguments as String, 1)
            "deleteSurroundingText" -> {
                if (ic != null) {
                    val selected = ic.getSelectedText(0)
                    if (!selected.isNullOrEmpty()) {
                        ic.commitText("", 1)
                    } else {
                        ic.deleteSurroundingTextInCodePoints(
                            call.argument<Int>("before") ?: 1,
                            call.argument<Int>("after") ?: 0
                        )
                    }
                }
            }
            "getTextBeforeCursor" -> {
                result.success(ic?.getTextBeforeCursor(call.arguments as Int, 0)?.toString())
                return
            }
            "performEditorAction" -> {
                val steps = call.argument<Int>("cursorSteps")
                if (steps != null) {
                    val extracted = ic?.getExtractedText(ExtractedTextRequest(), 0)
                    if (extracted != null && extracted.text != null) {
                        val base = extracted.selectionEnd.coerceAtLeast(0)
                        val target = (base + steps).coerceIn(0, extracted.text.length)
                        ic.setSelection(target, target)
                    } else {
                        val code = if (steps < 0) KeyEvent.KEYCODE_DPAD_LEFT else KeyEvent.KEYCODE_DPAD_RIGHT
                        repeat(kotlin.math.abs(steps)) { sendDownUpKeyEvents(code) }
                    }
                } else if (!sendDefaultEditorAction(true)) {
                    sendDownUpKeyEvents(KeyEvent.KEYCODE_ENTER)
                }
            }
            "performHaptic" -> keyboard?.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
            "requestSwitchIme" -> getSystemService(InputMethodManager::class.java).showInputMethodPicker()
            "reportTelemetry" -> if (keyStart != 0L) {
                val elapsed = SystemClock.uptimeMillis() - keyStart
                val us = call.argument<Number>("latency_us")
                Log.i("BoximePerf", "key_to_frame_ms=$elapsed frame0_us=$us")
                keyStart = 0
            }
            else -> return result.notImplemented()
        }
        result.success(null)
    }

    override fun onDestroy() {
        channel.setMethodCallHandler(null)
        keyboard?.detachFromFlutterEngine()
        keyboard = null
        engine.lifecycleChannel.appIsDetached()
        super.onDestroy()
    }
}
