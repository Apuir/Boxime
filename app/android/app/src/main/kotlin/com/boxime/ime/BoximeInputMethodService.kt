package com.boxime.ime

import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.SurfaceTexture
import android.inputmethodservice.InputMethodService
import android.os.Build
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
import android.view.ViewGroup
import android.view.WindowInsets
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
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt

class BoximeInputMethodService : InputMethodService() {
    private val engine by lazy {
        checkNotNull(FlutterEngineCache.getInstance().get(BoximeApplication.IME_ENGINE))
    }
    private lateinit var channel: MethodChannel
    private var rootContainer: FrameLayout? = null
    private var keyboard: FlutterView? = null
    private var currentBox: ResolvedNativeWindowBox? = null
    private var activeGeometry: NativeOrientationGeometry? = null
    private var lastIsLandscape: Boolean = false
    private var floating = false
    private var resizeEditing = false
    private var sessionDockOverride = false

    // Raw-screen-coordinate floating drag state prevents view-translation feedback oscillation.
    private var draggingFloating = false
    private var downRawX = 0f
    private var downRawY = 0f
    private var lastRawX = 0f
    private var lastRawY = 0f
    private var dragOriginLeftPx = 0
    private var dragOriginTopPx = 0

    private var popupStart = 0L
    private var keyStart = 0L
    private var cold = true
    private val position = IntArray(2)

    private val settingsListener = object : BoximeSettingsStore.Listener {
        override val origin: String = "ims_native"
        override fun onSettingsChanged(json: String?, revision: Long) {
            if (!resizeEditing && !draggingFloating) {
                activeGeometry = NativeOrientationGeometry.fromSettingsJson(json, isLandscape())
                applyWindowLayout()
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        BoximeSettingsStore.init(filesDir)
        lastIsLandscape = isLandscape()
        activeGeometry = NativeOrientationGeometry.fromSettingsJson(
            BoximeSettingsStore.currentJson(),
            lastIsLandscape
        )
        BoximeSettingsStore.addListener(settingsListener)
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, "com.boxime.ime/host")
        channel.setMethodCallHandler(::handleCall)
        window.window?.setBackgroundDrawableResource(android.R.color.transparent)
    }

    override fun onEvaluateFullscreenMode() = false

    private fun isLandscape(): Boolean =
        resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE

    private fun screenDimensionsPx(): Pair<Int, Int> {
        val dm = resources.displayMetrics
        val decor = window?.window?.decorView
        val w = if (decor != null && decor.width > 0) decor.width else dm.widthPixels
        val h = if (decor != null && decor.height > 0) decor.height else dm.heightPixels
        return max(w, 1) to max(h, 1)
    }

    private fun safeInsetsPx(): Pair<Int, Int> {
        val rootInsets = window?.window?.decorView?.rootWindowInsets ?: return 0 to 0
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val sys = rootInsets.getInsetsIgnoringVisibility(
                WindowInsets.Type.statusBars() or WindowInsets.Type.displayCutout()
            )
            val nav = rootInsets.getInsetsIgnoringVisibility(WindowInsets.Type.navigationBars())
            sys.top to nav.bottom
        } else {
            @Suppress("DEPRECATION")
            rootInsets.systemWindowInsetTop to rootInsets.systemWindowInsetBottom
        }
    }

    override fun onCreateInputView(): View {
        keyboard?.detachFromFlutterEngine()
        val texture = FlutterTextureView(this).apply { isOpaque = false }
        val view = FlutterView(this, texture)
        view.setBackgroundColor(Color.TRANSPARENT)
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
        view.setOnTouchListener { _, event -> handleSurfaceTouch(event) }
        view.attachToFlutterEngine(engine)
        keyboard = view

        val container = FrameLayout(this).apply {
            setBackgroundColor(Color.TRANSPARENT)
            clipChildren = false
            clipToPadding = false
            addView(view, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
            ))
        }
        rootContainer = container
        lastIsLandscape = isLandscape()
        activeGeometry = NativeOrientationGeometry.fromSettingsJson(
            BoximeSettingsStore.currentJson(),
            lastIsLandscape
        )
        applyWindowLayout()
        return container
    }

    private fun handleSurfaceTouch(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                keyStart = event.eventTime
                downRawX = event.rawX
                downRawY = event.rawY
                lastRawX = event.rawX
                lastRawY = event.rawY
            }
            MotionEvent.ACTION_MOVE -> {
                lastRawX = event.rawX
                lastRawY = event.rawY
                if (draggingFloating) {
                    updateFloatingDrag(event.rawX, event.rawY)
                    return true
                }
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                lastRawX = event.rawX
                lastRawY = event.rawY
                if (draggingFloating) {
                    finishFloatingDrag(commit = event.actionMasked == MotionEvent.ACTION_UP)
                }
            }
        }
        return false
    }

    private fun beginFloatingDrag() {
        val view = keyboard ?: return
        val box = currentBox ?: return
        if (!floating || !box.floating) return
        val lp = view.layoutParams as? FrameLayout.LayoutParams ?: return
        draggingFloating = true
        dragOriginLeftPx = lp.leftMargin
        dragOriginTopPx = lp.topMargin
        updateFloatingDrag(lastRawX, lastRawY)
    }

    private fun updateFloatingDrag(rawX: Float, rawY: Float) {
        val view = keyboard ?: return
        val box = currentBox ?: return
        if (!floating) return
        val lp = view.layoutParams as? FrameLayout.LayoutParams ?: return
        val dx = (rawX - downRawX).roundToInt()
        val dy = (rawY - downRawY).roundToInt()
        val nextLeft = (dragOriginLeftPx + dx).coerceIn(box.minLeftPx, box.maxLeftPx)
        val nextTop = (dragOriginTopPx + dy).coerceIn(box.minTopPx, box.maxTopPx)
        if (nextLeft != lp.leftMargin || nextTop != lp.topMargin) {
            lp.leftMargin = nextLeft
            lp.topMargin = nextTop
            view.layoutParams = lp
            rootContainer?.requestLayout()
            window?.window?.decorView?.requestLayout()
        }
    }

    private fun finishFloatingDrag(commit: Boolean) {
        draggingFloating = false
        val view = keyboard ?: return
        val box = currentBox ?: return
        val lp = view.layoutParams as? FrameLayout.LayoutParams ?: return
        val (fx, fy) = BoximeWindowGeometry.computeFractions(lp.leftMargin, lp.topMargin, box)
        currentBox = box.copy(leftPx = lp.leftMargin, topPx = lp.topMargin)
        activeGeometry = activeGeometry?.copy(
            floatingXFraction = fx,
            floatingYFraction = fy
        )
        if (commit) {
            channel.invokeMethod(
                "floatingPositionCommitted",
                mapOf(
                    "isLandscape" to isLandscape(),
                    "xFraction" to fx.toDouble(),
                    "yFraction" to fy.toDouble(),
                )
            )
        }
    }

    private fun applyWindowLayout() {
        val container = rootContainer ?: return
        val view = keyboard ?: return
        val dm = resources.displayMetrics
        val (screenW, screenH) = screenDimensionsPx()
        val (topInset, bottomInset) = safeInsetsPx()
        val landscape = isLandscape()
        val geometry = activeGeometry ?: NativeOrientationGeometry.fromSettingsJson(
            BoximeSettingsStore.currentJson(),
            landscape
        )
        val box = BoximeWindowGeometry.resolve(
            geometry = geometry,
            screenWidthPx = screenW,
            screenHeightPx = screenH,
            density = dm.density,
            isLandscape = landscape,
            smallestWidthDp = resources.configuration.smallestScreenWidthDp.toFloat(),
            topInsetPx = topInset,
            bottomInsetPx = bottomInset,
            sessionDockOverride = sessionDockOverride,
        )
        currentBox = box
        floating = box.floating

        val containerLp = container.layoutParams ?: ViewGroup.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT
        )
        val viewLp = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT
        )

        when {
            resizeEditing && box.floating -> {
                // Full-window edit stage lets users resize floating cards smoothly without window jitter.
                containerLp.width = ViewGroup.LayoutParams.MATCH_PARENT
                containerLp.height = screenH
                viewLp.width = ViewGroup.LayoutParams.MATCH_PARENT
                viewLp.height = screenH
                viewLp.gravity = Gravity.TOP or Gravity.START
                viewLp.leftMargin = 0
                viewLp.topMargin = 0
                viewLp.bottomMargin = 0
            }
            box.floating -> {
                // Full-window transparent host lets the floating card move anywhere safely while
                // onComputeInsets restricts touch capture strictly to the card bounds.
                containerLp.width = ViewGroup.LayoutParams.MATCH_PARENT
                containerLp.height = screenH
                viewLp.width = box.widthPx
                viewLp.height = box.heightPx
                viewLp.gravity = Gravity.TOP or Gravity.START
                viewLp.leftMargin = box.leftPx
                viewLp.topMargin = box.topPx
                viewLp.bottomMargin = 0
            }
            resizeEditing -> {
                // Fixed-height edit stage prevents window-origin oscillation while dragging top handle.
                val stageH = BoximeWindowGeometry.editStageHeightPx(screenH, dm.density, landscape)
                containerLp.width = ViewGroup.LayoutParams.MATCH_PARENT
                containerLp.height = stageH
                viewLp.width = ViewGroup.LayoutParams.MATCH_PARENT
                viewLp.height = stageH
                viewLp.gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
                viewLp.leftMargin = 0
                viewLp.topMargin = 0
                viewLp.bottomMargin = 0
            }
            else -> {
                val totalDockedH = box.heightPx + box.bottomOffsetPx
                containerLp.width = ViewGroup.LayoutParams.MATCH_PARENT
                containerLp.height = totalDockedH
                viewLp.width = ViewGroup.LayoutParams.MATCH_PARENT
                viewLp.height = box.heightPx
                viewLp.gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
                viewLp.leftMargin = 0
                viewLp.topMargin = 0
                viewLp.bottomMargin = box.bottomOffsetPx
            }
        }

        container.minimumHeight = when {
            box.floating -> screenH
            resizeEditing -> BoximeWindowGeometry.editStageHeightPx(screenH, dm.density, landscape)
            else -> box.heightPx + box.bottomOffsetPx
        }
        container.layoutParams = containerLp
        view.layoutParams = viewLp
        view.requestLayout()
        container.requestLayout()
        window?.window?.decorView?.requestLayout()
    }

    private fun pushHostMetrics() {
        val dm = resources.displayMetrics
        val density = max(dm.density, 0.5f)
        val (screenW, screenH) = screenDimensionsPx()
        val (topInset, bottomInset) = safeInsetsPx()
        channel.invokeMethod(
            "hostMetrics",
            mapOf(
                "screenWidthDp" to (screenW / density).toDouble(),
                "screenHeightDp" to (screenH / density).toDouble(),
                "isLandscape" to isLandscape(),
                "smallestWidthDp" to resources.configuration.smallestScreenWidthDp.toDouble(),
                "topInsetDp" to (topInset / density).toDouble(),
                "bottomInsetDp" to (bottomInset / density).toDouble(),
            )
        )
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        val landscape = newConfig.orientation == Configuration.ORIENTATION_LANDSCAPE
        if (landscape != lastIsLandscape) {
            lastIsLandscape = landscape
            // Leaving landscape resets temporary redock override so next landscape auto-floats again.
            sessionDockOverride = false
            draggingFloating = false
            resizeEditing = false
            activeGeometry = NativeOrientationGeometry.fromSettingsJson(
                BoximeSettingsStore.currentJson(),
                landscape
            )
            applyWindowLayout()
            pushHostMetrics()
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
        val rootH = view.rootView.height
        val overlayMode = floating || resizeEditing
        val top = if (overlayMode) rootH else y
        outInsets.contentTopInsets = top
        outInsets.visibleTopInsets = top
        outInsets.touchableInsets = Insets.TOUCHABLE_INSETS_REGION
        outInsets.touchableRegion.set(x, y, x + view.width, y + view.height)
    }

    override fun onStartInputView(info: EditorInfo?, restarting: Boolean) {
        popupStart = SystemClock.uptimeMillis()
        super.onStartInputView(info, restarting)
        engine.lifecycleChannel.appIsResumed()
        activeGeometry = NativeOrientationGeometry.fromSettingsJson(
            BoximeSettingsStore.currentJson(),
            isLandscape()
        )
        applyWindowLayout()
        pushHostMetrics()
        rootContainer?.post {
            if (rootContainer != null && keyboard != null) {
                applyWindowLayout()
                pushHostMetrics()
            }
        }
        if (!restarting) channel.invokeMethod("resetSession", null)
    }

    override fun onFinishInputView(finishingInput: Boolean) {
        popupStart = 0
        keyStart = 0
        draggingFloating = false
        if (resizeEditing) {
            resizeEditing = false
            applyWindowLayout()
        }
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
                        repeat(abs(steps)) { sendDownUpKeyEvents(code) }
                    }
                } else if (!sendDefaultEditorAction(true)) {
                    sendDownUpKeyEvents(KeyEvent.KEYCODE_ENTER)
                }
            }
            "performHaptic" -> keyboard?.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
            "requestSwitchIme" -> getSystemService(InputMethodManager::class.java).showInputMethodPicker()
            "dismissKeyboard" -> requestHideSelf(0)
            "openSettingsApp" -> {
                val intent = Intent(this, MainActivity::class.java).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                }
                startActivity(intent)
            }
            "syncWindowGeometry" -> {
                val args = call.arguments as? Map<*, *>
                if (args != null) {
                    val landscape = isLandscape()
                    resizeEditing = (args["resizeEditing"] as? Boolean) ?: false
                    sessionDockOverride = (args["sessionDockOverride"] as? Boolean) ?: false
                    val geomMap = args["geometry"] as? Map<*, *>
                    if (geomMap != null) {
                        activeGeometry = NativeOrientationGeometry.fromMap(geomMap, landscape)
                    }
                    applyWindowLayout()
                }
            }
            "beginFloatingDrag" -> beginFloatingDrag()
            "endFloatingDrag" -> {
                val commit = (call.arguments as? Boolean) ?: true
                if (draggingFloating) finishFloatingDrag(commit)
            }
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
        BoximeSettingsStore.removeListener(settingsListener)
        channel.setMethodCallHandler(null)
        keyboard?.detachFromFlutterEngine()
        keyboard = null
        rootContainer = null
        engine.lifecycleChannel.appIsDetached()
        super.onDestroy()
    }
}
