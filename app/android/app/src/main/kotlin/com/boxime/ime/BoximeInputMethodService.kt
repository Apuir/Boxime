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
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.TextureView
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.view.WindowInsets
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.ExtractedTextRequest
import android.view.inputmethod.InputMethodManager
import android.widget.FrameLayout
import android.widget.LinearLayout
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
    private var currentImeAction: String = "newline"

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
    private val containerPosition = IntArray(2)
    private val screenLoc = IntArray(2)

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
        BoximeFeedbackController.init(this)
        BoximeClipboardStore.init(this)
        BoximePhraseStore.init(filesDir)
        BoximeSmsCodeManager.init(this)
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

    override fun onConfigureWindow(win: Window, isFullscreen: Boolean, isCandidatesOnly: Boolean) {
        super.onConfigureWindow(win, isFullscreen, isCandidatesOnly)
        // Edge-to-edge full-screen transparent SoftInputWindow ensures landscape floating cards
        // have the full vertical screen height to move freely and resize changes apply on frame 0.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            win.setDecorFitsSystemWindows(false)
        }
        win.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
    }

    private fun isLandscape(): Boolean =
        resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE

    private fun displayBoundsPx(): Pair<Int, Int> {
        val wm = getSystemService(WindowManager::class.java)
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && wm != null) {
            val b = wm.currentWindowMetrics.bounds
            max(b.width(), 1) to max(b.height(), 1)
        } else {
            val dm = resources.displayMetrics
            max(dm.widthPixels, 1) to max(dm.heightPixels, 1)
        }
    }

    private fun hostCanvasDimensionsPx(): Pair<Int, Int> {
        val (displayW, displayH) = displayBoundsPx()
        val container = rootContainer
        if (container != null && container.width > 0 && container.height >= displayH / 2) {
            return container.width to container.height
        }
        return displayW to displayH
    }

    private fun rawSafeInsetsPx(): Pair<Int, Int> {
        val wm = getSystemService(WindowManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && wm != null) {
            val insets = wm.currentWindowMetrics.windowInsets
            val top = insets.getInsetsIgnoringVisibility(
                WindowInsets.Type.statusBars() or WindowInsets.Type.displayCutout()
            ).top
            val bottom = insets.getInsetsIgnoringVisibility(WindowInsets.Type.navigationBars()).bottom
            return top to bottom
        }
        val rootInsets = window?.window?.decorView?.rootWindowInsets ?: return 0 to 0
        @Suppress("DEPRECATION")
        return rootInsets.systemWindowInsetTop to rootInsets.systemWindowInsetBottom
    }

    private fun tappableBottomInsetPx(): Int {
        val wm = getSystemService(WindowManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && wm != null) {
            return wm.currentWindowMetrics.windowInsets
                .getInsetsIgnoringVisibility(WindowInsets.Type.tappableElement()).bottom
        }
        return 0
    }

    /**
     * Computes insets relative to rootContainer so we NEVER double-subtract status/nav bars
     * when the OEM already shifted the SoftInputWindow below the status bar.
     */
    private fun effectiveSafeInsetsPx(canvasH: Int): Pair<Int, Int> {
        val (rawTop, rawBottom) = rawSafeInsetsPx()
        val container = rootContainer ?: return rawTop to rawBottom
        if (!container.isAttachedToWindow || container.height <= 0) return rawTop to rawBottom
        val (_, displayH) = displayBoundsPx()
        container.getLocationOnScreen(screenLoc)
        val topAlreadyCleared = max(0, screenLoc[1])
        val bottomAlreadyCleared = max(0, displayH - (topAlreadyCleared + canvasH))
        val effTop = max(0, rawTop - topAlreadyCleared)
        val effBottom = max(0, rawBottom - bottomAlreadyCleared)
        return effTop to effBottom
    }

    private fun ensureFullWindowHost(container: FrameLayout) {
        val win = window?.window
        if (win != null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                win.setDecorFitsSystemWindows(false)
            }
            win.setLayout(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            )
        }
        val decor = win?.decorView
        var cur: View? = container
        while (cur != null && cur !== decor) {
            val parent = cur.parent as? ViewGroup ?: break
            val lp = cur.layoutParams
            if (lp != null) {
                var changed = false
                if (lp.width != ViewGroup.LayoutParams.MATCH_PARENT) {
                    lp.width = ViewGroup.LayoutParams.MATCH_PARENT
                    changed = true
                }
                if (lp.height != ViewGroup.LayoutParams.MATCH_PARENT) {
                    lp.height = ViewGroup.LayoutParams.MATCH_PARENT
                    changed = true
                }
                if (lp is LinearLayout.LayoutParams && lp.weight != 1f) {
                    lp.weight = 1f
                    changed = true
                }
                if (changed) {
                    cur.layoutParams = lp
                }
            }
            if (parent === decor) break
            cur = parent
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
        view.addOnLayoutChangeListener { _, l, t, r, b, ol, ot, or_, ob ->
            if (l != ol || t != ot || r != or_ || b != ob) {
                window?.window?.decorView?.invalidate()
            }
        }
        view.attachToFlutterEngine(engine)
        keyboard = view

        val container = object : FrameLayout(this) {
            override fun onAttachedToWindow() {
                super.onAttachedToWindow()
                ensureFullWindowHost(this)
                post {
                    if (rootContainer === this) {
                        ensureFullWindowHost(this)
                        applyWindowLayout()
                        pushHostMetrics()
                    }
                }
            }
        }.apply {
            setBackgroundColor(Color.TRANSPARENT)
            clipChildren = false
            clipToPadding = false
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            )
            addView(
                view,
                FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                    Gravity.TOP or Gravity.START
                )
            )
            addOnLayoutChangeListener { _, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom ->
                val newW = right - left
                val newH = bottom - top
                val oldW = oldRight - oldLeft
                val oldH = oldBottom - oldTop
                if ((newW != oldW || newH != oldH) && newW > 0 && newH > 0 && !draggingFloating) {
                    post {
                        if (rootContainer === this && !draggingFloating) {
                            applyWindowLayout()
                            pushHostMetrics()
                        }
                    }
                }
            }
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
            triggerImmediateRelayout()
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
        triggerImmediateRelayout()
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

    private fun triggerImmediateRelayout() {
        keyboard?.requestLayout()
        rootContainer?.requestLayout()
        rootContainer?.invalidate()
        window?.window?.decorView?.requestLayout()
        window?.window?.decorView?.invalidate()
    }

    private fun applyWindowLayout() {
        val container = rootContainer ?: return
        val view = keyboard ?: return
        ensureFullWindowHost(container)

        val dm = resources.displayMetrics
        val (screenW, screenH) = hostCanvasDimensionsPx()
        val (topInset, bottomInset) = effectiveSafeInsetsPx(screenH)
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
        if (box.floating) {
            Log.i(
                "BoximeGeom",
                "floating=${box.floating} canvas=${screenW}x${screenH} effInsets=$topInset,$bottomInset card=${box.widthPx}x${box.heightPx} yRange=${box.minTopPx}..${box.maxTopPx}"
            )
        }

        val viewLp = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
            Gravity.TOP or Gravity.START
        )

        when {
            resizeEditing -> {
                viewLp.width = screenW
                viewLp.height = screenH
                viewLp.leftMargin = 0
                viewLp.topMargin = 0
                viewLp.bottomMargin = 0
            }
            box.floating -> {
                viewLp.width = box.widthPx
                viewLp.height = box.heightPx
                viewLp.leftMargin = box.leftPx
                viewLp.topMargin = box.topPx
                viewLp.bottomMargin = 0
            }
            else -> {
                viewLp.width = screenW
                viewLp.height = box.heightPx
                viewLp.leftMargin = 0
                viewLp.topMargin = box.topPx
                viewLp.bottomMargin = 0
            }
        }

        view.layoutParams = viewLp
        triggerImmediateRelayout()
    }

    private fun pushHostMetrics() {
        val dm = resources.displayMetrics
        val density = max(dm.density, 0.5f)
        val (screenW, screenH) = hostCanvasDimensionsPx()
        val (topInset, bottomInset) = effectiveSafeInsetsPx(screenH)
        channel.invokeMethod(
            "hostMetrics",
            mapOf(
                "screenWidthDp" to (screenW / density).toDouble(),
                "screenHeightDp" to (screenH / density).toDouble(),
                "isLandscape" to isLandscape(),
                "smallestWidthDp" to resources.configuration.smallestScreenWidthDp.toDouble(),
                "topInsetDp" to (topInset / density).toDouble(),
                "bottomInsetDp" to (bottomInset / density).toDouble(),
                "tappableBottomInsetDp" to (tappableBottomInsetPx() / density).toDouble(),
                "dynamicSeedArgb" to BoximeFeedbackController.resolveDynamicSeedArgb(this),
                "imeAction" to currentImeAction,
            )
        )
    }

    private fun resolveImeActionName(info: EditorInfo?): String {
        if (info == null) return "newline"
        if ((info.imeOptions and EditorInfo.IME_FLAG_NO_ENTER_ACTION) != 0) return "newline"
        return when (info.imeOptions and EditorInfo.IME_MASK_ACTION) {
            EditorInfo.IME_ACTION_SEARCH -> "search"
            EditorInfo.IME_ACTION_SEND -> "send"
            EditorInfo.IME_ACTION_GO -> "go"
            EditorInfo.IME_ACTION_NEXT -> "next"
            EditorInfo.IME_ACTION_DONE -> "done"
            else -> "newline"
        }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        val landscape = newConfig.orientation == Configuration.ORIENTATION_LANDSCAPE
        if (landscape != lastIsLandscape) {
            lastIsLandscape = landscape
            sessionDockOverride = false
            draggingFloating = false
            resizeEditing = false
            activeGeometry = NativeOrientationGeometry.fromSettingsJson(
                BoximeSettingsStore.currentJson(),
                landscape
            )
            applyWindowLayout()
            pushHostMetrics()
            rootContainer?.post {
                if (rootContainer != null && keyboard != null) {
                    applyWindowLayout()
                    pushHostMetrics()
                }
            }
        }
    }

    override fun onComputeInsets(outInsets: Insets) {
        val view = keyboard
        if (view == null || view.height == 0) {
            super.onComputeInsets(outInsets)
            return
        }
        val rootH = max(view.rootView.height, hostCanvasDimensionsPx().second)
        if (resizeEditing) {
            outInsets.contentTopInsets = rootH
            outInsets.visibleTopInsets = rootH
            outInsets.touchableInsets = Insets.TOUCHABLE_INSETS_FRAME
            return
        }

        val container = rootContainer
        val lp = view.layoutParams as? FrameLayout.LayoutParams
        val x: Int
        val y: Int
        val w: Int
        val h: Int
        if (container != null && lp != null && lp.width > 0 && lp.height > 0) {
            container.getLocationInWindow(containerPosition)
            x = containerPosition[0] + lp.leftMargin
            y = containerPosition[1] + lp.topMargin
            w = lp.width
            h = lp.height
        } else {
            view.getLocationInWindow(position)
            x = position[0]
            y = position[1]
            w = view.width
            h = view.height
        }

        if (floating) {
            // Floating cards render edge-to-edge with no idle 28dp air strip at top.
            outInsets.contentTopInsets = rootH
            outInsets.visibleTopInsets = rootH
            outInsets.touchableInsets = Insets.TOUCHABLE_INSETS_REGION
            outInsets.touchableRegion.set(x, y, x + w, y + h)
        } else {
            val screenW = max(view.rootView.width, hostCanvasDimensionsPx().first)
            val preeditPx =
                (NativeOrientationGeometry.PREEDIT_STRIP_DP * resources.displayMetrics.density).roundToInt()
            val visibleTop = (y + preeditPx).coerceAtMost(rootH)
            outInsets.contentTopInsets = visibleTop
            outInsets.visibleTopInsets = visibleTop
            outInsets.touchableInsets = Insets.TOUCHABLE_INSETS_REGION
            outInsets.touchableRegion.set(0, visibleTop, screenW, rootH)
        }
    }

    override fun onUpdateSelection(
        oldSelStart: Int,
        oldSelEnd: Int,
        newSelStart: Int,
        newSelEnd: Int,
        candidatesStart: Int,
        candidatesEnd: Int,
    ) {
        super.onUpdateSelection(
            oldSelStart,
            oldSelEnd,
            newSelStart,
            newSelEnd,
            candidatesStart,
            candidatesEnd,
        )
        if (candidatesStart >= 0 && candidatesEnd > candidatesStart) {
            val outsideComposing = newSelStart < candidatesStart ||
                newSelStart > candidatesEnd ||
                newSelEnd < candidatesStart ||
                newSelEnd > candidatesEnd
            if (outsideComposing) {
                currentInputConnection?.finishComposingText()
                channel.invokeMethod("externalCursorMoved", null)
            }
        }
    }

    override fun onStartInputView(info: EditorInfo?, restarting: Boolean) {
        popupStart = SystemClock.uptimeMillis()
        super.onStartInputView(info, restarting)
        engine.lifecycleChannel.appIsResumed()
        currentImeAction = resolveImeActionName(info)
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
        val leftContext = try {
            currentInputConnection?.getTextBeforeCursor(24, 0)?.toString() ?: ""
        } catch (_: Exception) {
            ""
        }
        if (!restarting) {
            channel.invokeMethod("resetSession", mapOf("leftContext" to leftContext))
        } else {
            channel.invokeMethod("setLeftContext", leftContext)
        }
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

    private fun commitSmsCodeSafely(code: String) {
        val ic = currentInputConnection ?: return
        ic.finishComposingText()
        ic.commitText(code, 1)
        // Multi-cell OTP fields sometimes accept only the first character on batch commit;
        // verify with readback and fall back to per-character commits if truncated.
        val tail = ic.getTextBeforeCursor(code.length, 0)?.toString()
        if (tail != null && !tail.endsWith(code) && code.length > 1) {
            if (tail.endsWith(code.substring(0, 1))) {
                for (i in 1 until code.length) {
                    ic.commitText(code[i].toString(), 1)
                }
            }
        }
        BoximeSmsCodeManager.clearCurrentCode()
    }

    private fun dispatchKeyEventWithMeta(keyCode: Int, metaState: Int) {
        val ic = currentInputConnection
        if (ic != null) {
            val now = SystemClock.uptimeMillis()
            ic.sendKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_DOWN, keyCode, 0, metaState))
            ic.sendKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_UP, keyCode, 0, metaState))
        } else {
            sendDownUpKeyEvents(keyCode)
        }
    }

    private fun handleEditorCommand(command: String, extendSelection: Boolean) {
        val ic = currentInputConnection ?: return
        ic.finishComposingText()
        when (command) {
            "selectAll" -> ic.performContextMenuAction(android.R.id.selectAll)
            "copy" -> ic.performContextMenuAction(android.R.id.copy)
            "cut" -> ic.performContextMenuAction(android.R.id.cut)
            "paste" -> ic.performContextMenuAction(android.R.id.paste)
            "moveHome" -> {
                val extracted = ic.getExtractedText(ExtractedTextRequest(), 0)
                if (extracted?.text != null) {
                    val anchor = extracted.selectionStart.coerceAtLeast(0)
                    ic.setSelection(if (extendSelection) anchor else 0, 0)
                } else {
                    dispatchKeyEventWithMeta(
                        KeyEvent.KEYCODE_MOVE_HOME,
                        if (extendSelection) KeyEvent.META_SHIFT_ON else 0
                    )
                }
            }
            "moveEnd" -> {
                val extracted = ic.getExtractedText(ExtractedTextRequest(), 0)
                if (extracted?.text != null) {
                    val end = extracted.text.length
                    val anchor = extracted.selectionStart.coerceAtLeast(0)
                    ic.setSelection(if (extendSelection) anchor else end, end)
                } else {
                    dispatchKeyEventWithMeta(
                        KeyEvent.KEYCODE_MOVE_END,
                        if (extendSelection) KeyEvent.META_SHIFT_ON else 0
                    )
                }
            }
            "left", "right" -> {
                val delta = if (command == "left") -1 else 1
                val extracted = ic.getExtractedText(ExtractedTextRequest(), 0)
                if (extracted?.text != null) {
                    val len = extracted.text.length
                    val start = extracted.selectionStart.coerceIn(0, len)
                    val end = extracted.selectionEnd.coerceIn(0, len)
                    if (extendSelection) {
                        ic.setSelection(start, (end + delta).coerceIn(0, len))
                    } else {
                        val target = (end + delta).coerceIn(0, len)
                        ic.setSelection(target, target)
                    }
                } else {
                    val code = if (delta < 0) KeyEvent.KEYCODE_DPAD_LEFT else KeyEvent.KEYCODE_DPAD_RIGHT
                    dispatchKeyEventWithMeta(code, if (extendSelection) KeyEvent.META_SHIFT_ON else 0)
                }
            }
            "up" -> dispatchKeyEventWithMeta(
                KeyEvent.KEYCODE_DPAD_UP,
                if (extendSelection) KeyEvent.META_SHIFT_ON else 0
            )
            "down" -> dispatchKeyEventWithMeta(
                KeyEvent.KEYCODE_DPAD_DOWN,
                if (extendSelection) KeyEvent.META_SHIFT_ON else 0
            )
        }
    }

    private fun handleCall(call: MethodCall, result: MethodChannel.Result) {
        val ic = currentInputConnection
        when (call.method) {
            "editorCommand" -> {
                val cmd = call.argument<String>("command") ?: ""
                val extend = call.argument<Boolean>("extendSelection") ?: false
                if (cmd.isNotEmpty()) handleEditorCommand(cmd, extend)
            }
            "commitText" -> ic?.commitText(call.arguments as String, 1)
            "commitSmsCode" -> {
                val code = call.arguments as? String
                if (!code.isNullOrEmpty()) commitSmsCodeSafely(code)
            }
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
                        val code =
                            if (steps < 0) KeyEvent.KEYCODE_DPAD_LEFT else KeyEvent.KEYCODE_DPAD_RIGHT
                        repeat(abs(steps)) { sendDownUpKeyEvents(code) }
                    }
                } else if (!sendDefaultEditorAction(true)) {
                    sendDownUpKeyEvents(KeyEvent.KEYCODE_ENTER)
                }
            }
            "performHaptic" -> BoximeFeedbackController.performKeyFeedback(keyboard)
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
