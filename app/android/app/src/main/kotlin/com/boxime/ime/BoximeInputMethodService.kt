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
import org.json.JSONObject
import android.icu.text.BreakIterator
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
import android.view.inputmethod.InputConnection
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
    private var handwritingFullScreen = false
    private var handwritingDockHeightDp = 152f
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

    // Session-scoped IME edit history so Undo/Redo work reliably across all Android apps
    // (including WebViews, search bars, and custom editors that ignore android.R.id.undo).
    private data class ImeEditOp(
        val deleted: String,
        val deletedAfter: String,
        val inserted: String,
        val timestampMs: Long,
    )

    private val undoStack = ArrayDeque<ImeEditOp>()
    private val redoStack = ArrayDeque<ImeEditOp>()
    private val maxUndoDepth = 64

    private var popupStart = 0L
    private var keyStart = 0L
    private var cold = true
    private var lastSyncedCursorContext: String? = null
    private val composition = EditorComposition()
    private var committedWord: CommittedWord? = null
    private var privateContext = true
    private var currentPolicy = EditorPolicy(false, true, "text")
    private var editorKey: Pair<String?, Int?>? = null
    private var sessionId = 0L
    private var codeInserted = false
    private var incognito = false

    private fun updatePrivacy(json: String?) {
        val settings = json?.let { runCatching { JSONObject(it) }.getOrNull() }
        val packages = settings?.optJSONArray("incognito_packages")
        incognito = settings?.optBoolean("incognito") == true ||
            (packages != null && (0 until packages.length()).any { packages.optString(it) == editorKey?.first })
        privateContext = currentPolicy.noLearning || incognito || codeInserted
        if (privateContext) {
            committedWord = null
            lastSyncedCursorContext = null
            undoStack.clear()
            redoStack.clear()
        }
        BoximeClipboardStore.setSessionPrivate(privateContext)
    }

    private fun notifyPolicy(reset: Boolean) {
        updateVoiceWindow(reset)
        channel.invokeMethod("inputViewStarted", currentPolicy.payload() + mapOf(
            "incognito" to incognito, "noLearning" to (currentPolicy.noLearning || codeInserted),
            "session" to sessionId, "reset" to reset,
        ))
    }
    private var viewActive = false
    private var windowShown = false

    private fun updateVoiceWindow(reset: Boolean = false) {
        // A soft input window normally does not take focus from its target editor.
        BoximeVoiceManager.updateImeWindow(
            visible = viewActive && windowShown,
            allowed = !currentPolicy.password && currentInputEditorInfo != null && currentInputConnection != null,
            reset = reset,
        )
    }

    override fun onWindowShown() {
        super.onWindowShown()
        windowShown = true
        updateVoiceWindow()
    }

    override fun onWindowHidden() {
        windowShown = false
        updateVoiceWindow()
        super.onWindowHidden()
    }
    private val position = IntArray(2)
    private val containerPosition = IntArray(2)
    private val screenLoc = IntArray(2)

    private val settingsListener = object : BoximeSettingsStore.Listener {
        override val origin: String = "ims_native"
        override fun onSettingsChanged(json: String?, revision: Long) {
            if (viewActive) {
                val previous = incognito
                updatePrivacy(json)
                if (incognito != previous) {
                    currentInputConnection?.finishComposingText()
                    composition.reset()
                    notifyPolicy(true)
                }
            }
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
        BoximeHandwritingManager.init(this)
        BoximeVoiceManager.init(this)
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
            win.attributes = win.attributes.apply {
                layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            }
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            win.attributes = win.attributes.apply {
                layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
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
                win.attributes = win.attributes.apply {
                    layoutInDisplayCutoutMode =
                        WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
                }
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
        val (screenW, screenH) = hostCanvasDimensionsPx()
        // Refresh full-screen drag bounds right before dragging so orientation or
        // canvas transitions never impose stale limits.
        currentBox = box.copy(
            minLeftPx = 0,
            maxLeftPx = max(0, screenW - lp.width),
            minTopPx = 0,
            maxTopPx = max(0, screenH - lp.height),
        )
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
            resizeEditing || handwritingFullScreen -> {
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
            handwritingFullScreen = false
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
        if (resizeEditing || draggingFloating) {
            outInsets.contentTopInsets = rootH
            outInsets.visibleTopInsets = rootH
            outInsets.touchableInsets = Insets.TOUCHABLE_INSETS_FRAME
            return
        }
        if (handwritingFullScreen) {
            // Full-screen handwriting keeps the host app pushed above the opaque bottom
            // candidate + punctuation/function dock while capturing strokes across the screen.
            val dockDp = handwritingDockHeightDp.coerceIn(96f, 320f)
            val bottomStripPx = (dockDp * resources.displayMetrics.density).roundToInt() +
                effectiveSafeInsetsPx(rootH).second
            val stripTop = (rootH - bottomStripPx).coerceIn(0, rootH)
            outInsets.contentTopInsets = stripTop
            outInsets.visibleTopInsets = stripTop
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
        if (!viewActive) return
        val cursorMovedOutside = composition.endedExternally(
            oldSelEnd, newSelStart, newSelEnd, candidatesStart, candidatesEnd,
        )
        if (cursorMovedOutside) {
            if (candidatesStart >= 0 && candidatesEnd > candidatesStart) {
                currentInputConnection?.finishComposingText()
            }
            composition.reset()
            channel.invokeMethod("externalCursorMoved", null)
        }
        val notComposing = (candidatesStart < 0 && candidatesEnd < 0) || cursorMovedOutside
        if (cursorMovedOutside || newSelStart != newSelEnd || newSelStart < 0) committedWord = null
        if (notComposing && newSelStart == newSelEnd && newSelStart >= 0) {
            val leftContext = readLeftContext()
            if (committedWord?.acknowledge(newSelEnd, leftContext) == false) committedWord = null
            if (cursorMovedOutside || leftContext != lastSyncedCursorContext) {
                lastSyncedCursorContext = leftContext
                channel.invokeMethod("cursorContextChanged", leftContext)
            }
        }
    }

    private fun readLeftContext(): String {
        if (privateContext) return ""
        return try {
            currentInputConnection?.getTextBeforeCursor(48, 0)?.toString().orEmpty()
        } catch (_: RuntimeException) {
            ""
        }
    }

    override fun onStartInputView(info: EditorInfo?, restarting: Boolean) {
        popupStart = SystemClock.uptimeMillis()
        super.onStartInputView(info, restarting)
        engine.lifecycleChannel.appIsResumed()
        val resumedView = viewActive
        viewActive = true
        val key = info?.packageName to info?.fieldId
        val policy = EditorPolicy.resolve(info?.inputType ?: 0, info?.imeOptions ?: 0, info?.hintText?.toString().orEmpty())
        val newField = !resumedView || !restarting || key != editorKey || currentPolicy != policy
        if (newField) {
            committedWord = null
            codeInserted = false
            sessionId++
        }
        currentPolicy = policy
        editorKey = key
        updatePrivacy(BoximeSettingsStore.currentJson())
        notifyPolicy(newField)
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
        val leftContext = readLeftContext()
        lastSyncedCursorContext = leftContext
        if (newField || (!privateContext && composition.lostOnRestart(leftContext))) {
            composition.reset()
            undoStack.clear()
            redoStack.clear()
            channel.invokeMethod("resetSession", mapOf("leftContext" to leftContext))
        } else {
            channel.invokeMethod("setLeftContext", leftContext)
        }
    }

    override fun onFinishInputView(finishingInput: Boolean) {
        popupStart = 0
        keyStart = 0
        lastSyncedCursorContext = null
        draggingFloating = false
        val wasTransientFull = resizeEditing || handwritingFullScreen
        if (wasTransientFull) {
            resizeEditing = false
            handwritingFullScreen = false
            applyWindowLayout()
        }
        endViewSession()
        engine.lifecycleChannel.appIsPaused()
        super.onFinishInputView(finishingInput)
    }

    override fun onFinishInput() {
        endViewSession()
        super.onFinishInput()
    }

    private fun endViewSession() {
        if (!viewActive) return
        viewActive = false
        committedWord = null
        updateVoiceWindow()
        undoStack.clear()
        redoStack.clear()
        lastSyncedCursorContext = null
        composition.reset()
        channel.invokeMethod("sessionHidden", null)
    }

    private fun recordEditOp(
        deleted: String = "",
        deletedAfter: String = "",
        inserted: String = "",
        coalesceDelete: Boolean = false,
    ) {
        if (privateContext) return
        if (deleted.isEmpty() && deletedAfter.isEmpty() && inserted.isEmpty()) return
        val now = SystemClock.uptimeMillis()
        if (coalesceDelete &&
            inserted.isEmpty() &&
            deletedAfter.isEmpty() &&
            undoStack.isNotEmpty()
        ) {
            val prev = undoStack.last()
            if (prev.inserted.isEmpty() &&
                prev.deletedAfter.isEmpty() &&
                now - prev.timestampMs <= 380L &&
                prev.deleted.length + deleted.length <= 64
            ) {
                undoStack.removeLast()
                undoStack.addLast(prev.copy(deleted = deleted + prev.deleted, timestampMs = now))
                redoStack.clear()
                return
            }
        }
        undoStack.addLast(ImeEditOp(deleted, deletedAfter, inserted, now))
        while (undoStack.size > maxUndoDepth) undoStack.removeFirst()
        redoStack.clear()
    }

    private fun performUndo(ic: InputConnection) {
        while (undoStack.isNotEmpty()) {
            val op = undoStack.removeLast()
            if (op.inserted.isNotEmpty()) {
                val tail = ic.getTextBeforeCursor(op.inserted.length, 0)?.toString()
                if (tail == null || !tail.endsWith(op.inserted)) {
                    // Cursor moved or editor changed externally; skip stale entry.
                    continue
                }
                ic.beginBatchEdit()
                try {
                    ic.deleteSurroundingText(op.inserted.length, 0)
                    if (op.deleted.isNotEmpty()) ic.commitText(op.deleted, 1)
                    if (op.deletedAfter.isNotEmpty()) ic.commitText(op.deletedAfter, 0)
                } finally {
                    ic.endBatchEdit()
                }
                redoStack.addLast(op)
                return
            } else {
                ic.beginBatchEdit()
                try {
                    if (op.deleted.isNotEmpty()) ic.commitText(op.deleted, 1)
                    if (op.deletedAfter.isNotEmpty()) ic.commitText(op.deletedAfter, 0)
                } finally {
                    ic.endBatchEdit()
                }
                redoStack.addLast(op)
                return
            }
        }
        // Fallback for edits made outside our session: try context menu action and
        // verify whether the editor text actually changed before deciding on Ctrl+Z.
        val beforeSnap = ic.getTextBeforeCursor(64, 0)?.toString()
        val afterSnap = ic.getTextAfterCursor(64, 0)?.toString()
        val handled = ic.performContextMenuAction(android.R.id.undo)
        val afterUndoBefore = ic.getTextBeforeCursor(64, 0)?.toString()
        val afterUndoAfter = ic.getTextAfterCursor(64, 0)?.toString()
        if (!handled || (beforeSnap == afterUndoBefore && afterSnap == afterUndoAfter)) {
            dispatchKeyEventWithMeta(KeyEvent.KEYCODE_Z, KeyEvent.META_CTRL_ON)
        }
    }

    private fun performRedo(ic: InputConnection) {
        while (redoStack.isNotEmpty()) {
            val op = redoStack.removeLast()
            if (op.deleted.isNotEmpty()) {
                val tail = ic.getTextBeforeCursor(op.deleted.length, 0)?.toString()
                if (tail == null || !tail.endsWith(op.deleted)) {
                    continue
                }
            }
            if (op.deletedAfter.isNotEmpty()) {
                val head = ic.getTextAfterCursor(op.deletedAfter.length, 0)?.toString()
                if (head == null || !head.startsWith(op.deletedAfter)) {
                    continue
                }
            }
            ic.beginBatchEdit()
            try {
                if (op.deleted.isNotEmpty() || op.deletedAfter.isNotEmpty()) {
                    ic.deleteSurroundingText(op.deleted.length, op.deletedAfter.length)
                }
                if (op.inserted.isNotEmpty()) ic.commitText(op.inserted, 1)
            } finally {
                ic.endBatchEdit()
            }
            undoStack.addLast(op)
            return
        }
        val beforeSnap = ic.getTextBeforeCursor(64, 0)?.toString()
        val afterSnap = ic.getTextAfterCursor(64, 0)?.toString()
        val handled = ic.performContextMenuAction(android.R.id.redo)
        val afterRedoBefore = ic.getTextBeforeCursor(64, 0)?.toString()
        val afterRedoAfter = ic.getTextAfterCursor(64, 0)?.toString()
        if (!handled || (beforeSnap == afterRedoBefore && afterSnap == afterRedoAfter)) {
            dispatchKeyEventWithMeta(
                KeyEvent.KEYCODE_Z,
                KeyEvent.META_CTRL_ON or KeyEvent.META_SHIFT_ON
            )
        }
    }

    private fun deleteSurroundingWithStatus(
        ic: InputConnection,
        before: Int,
        after: Int,
    ): Map<String, Boolean> {
        if (privateContext) {
            sendDownUpKeyEvents(KeyEvent.KEYCODE_DEL)
            return mapOf("deleted" to true, "hasMore" to true)
        }
        val selected = ic.getSelectedText(0)?.toString()
        if (!selected.isNullOrEmpty()) {
            recordEditOp(deleted = selected)
            ic.commitText("", 1)
            val remaining = ic.getTextBeforeCursor(1, 0)
            val hasMore = remaining == null || remaining.isNotEmpty()
            return mapOf("deleted" to true, "hasMore" to hasMore)
        }
        val probeLen = max(before * 2, 64)
        val beforeRaw = ic.getTextBeforeCursor(probeLen, 0)
        if (beforeRaw != null && beforeRaw.isEmpty()) {
            val extracted = ic.getExtractedText(ExtractedTextRequest(), 0)
            val hasLeading = extracted != null && (extracted.selectionStart > 0 || extracted.selectionEnd > 0)
            if (!hasLeading) {
                return mapOf("deleted" to false, "hasMore" to false)
            }
        }
        val beforeStr = beforeRaw?.toString()
        val removedPiece = if (!beforeStr.isNullOrEmpty()) {
            var idx = beforeStr.length
            var cpCount = 0
            while (idx > 0 && cpCount < before) {
                idx = Character.offsetByCodePoints(beforeStr, idx, -1)
                cpCount += 1
            }
            if (before == 1) {
                val chars = BreakIterator.getCharacterInstance()
                chars.setText(beforeStr)
                val start = chars.preceding(beforeStr.length)
                if (start >= 0 && (start > 0 || beforeStr.length < probeLen)) idx = start
            }
            beforeStr.substring(idx)
        } else {
            ""
        }
        val count = if (removedPiece.isEmpty()) before else removedPiece.codePointCount(0, removedPiece.length)
        val ok = ic.deleteSurroundingTextInCodePoints(count, after)
        val afterRaw = ic.getTextBeforeCursor(probeLen, 0)
        val afterStr = afterRaw?.toString()
        val actuallyChanged = when {
            beforeStr != null && afterStr != null -> beforeStr != afterStr || (ok && beforeStr.length == probeLen)
            else -> ok
        }
        if (actuallyChanged && removedPiece.isNotEmpty()) {
            recordEditOp(deleted = removedPiece, coalesceDelete = (before == 1 && after == 0))
        }
        val hasMore = when {
            !actuallyChanged -> false
            afterStr != null -> afterStr.isNotEmpty()
            else -> true
        }
        return mapOf("deleted" to actuallyChanged, "hasMore" to hasMore)
    }

    private fun commitSmsCodeSafely(code: String) {
        val ic = currentInputConnection ?: return
        // Do not send an inserted code back through context prediction or undo.
        codeInserted = true
        updatePrivacy(BoximeSettingsStore.currentJson())
        notifyPolicy(true)
        composition.reset()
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
        if (privateContext && (command == "undo" || command == "redo")) return
        if (currentPolicy.password && command != "paste") return
        ic.finishComposingText()
        when (command) {
            "undo" -> performUndo(ic)
            "redo" -> performRedo(ic)
            "selectAll" -> ic.performContextMenuAction(android.R.id.selectAll)
            "copy" -> ic.performContextMenuAction(android.R.id.copy)
            "cut" -> {
                val sel = ic.getSelectedText(0)?.toString() ?: ""
                if (ic.performContextMenuAction(android.R.id.cut) && sel.isNotEmpty()) {
                    recordEditOp(deleted = sel)
                }
            }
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

    private fun clearEntireInputField() {
        val ic = currentInputConnection ?: return
        ic.beginBatchEdit()
        try {
            ic.finishComposingText()
            val extracted = ic.getExtractedText(ExtractedTextRequest(), 0)
            if (extracted?.text != null) {
                val full = extracted.text.toString()
                if (full.isNotEmpty()) {
                    val split = extracted.selectionEnd.coerceIn(0, full.length)
                    recordEditOp(
                        deleted = full.substring(0, split),
                        deletedAfter = full.substring(split),
                    )
                    ic.setSelection(0, full.length)
                    ic.commitText("", 1)
                    return
                }
            }
            val beforeText = ic.getTextBeforeCursor(10000, 0)?.toString() ?: ""
            val afterText = ic.getTextAfterCursor(10000, 0)?.toString() ?: ""
            if (beforeText.isNotEmpty() || afterText.isNotEmpty()) {
                recordEditOp(deleted = beforeText, deletedAfter = afterText)
                ic.deleteSurroundingText(beforeText.length, afterText.length)
            } else {
                ic.performContextMenuAction(android.R.id.selectAll)
                val sel = ic.getSelectedText(0)?.toString() ?: ""
                if (sel.isNotEmpty()) recordEditOp(deleted = sel)
                ic.commitText("", 1)
            }
        } finally {
            ic.endBatchEdit()
        }
    }

    private fun replaceCandidate(ic: InputConnection, id: Long, replacement: String): Boolean {
        val word = committedWord ?: return false
        committedWord = null
        if (!viewActive || privateContext || replacement.isEmpty() || replacement.length > 128) return false
        val request = ExtractedTextRequest().apply { hintMaxChars = 160 }
        val state = ic.getExtractedText(request, 0) ?: return false
        val range = word.range(id, SystemClock.uptimeMillis(), state.selectionStart, state.selectionEnd,
            readLeftContext(), state.startOffset) ?: return false
        if (!ic.beginBatchEdit()) return false
        try {
            // Custom editors sometimes accept a selection request without selecting the range.
            // Never issue a backspace or a replacement on those editors.
            val end = range.last + 1
            if (!ic.setSelection(range.first, end)) return false
            val selected = ic.getExtractedText(request, 0)
            if (selected == null || selected.startOffset != 0 ||
                selected.selectionStart != range.first || selected.selectionEnd != end ||
                ic.getSelectedText(0)?.toString() != word.text) {
                if (selected?.selectionStart == range.first && selected.selectionEnd == end) {
                    ic.setSelection(end, end)
                }
                return false
            }
            if (!ic.commitText(replacement, 1)) {
                ic.setSelection(end, end)
                return false
            }
            recordEditOp(deleted = word.text, inserted = replacement)
            return true
        } finally {
            ic.endBatchEdit()
        }
    }

    private fun handleCall(call: MethodCall, result: MethodChannel.Result) {
        val ic = currentInputConnection
        if (call.method == "edit") {
            if (!viewActive || (call.argument<Number>("session")?.toLong() != sessionId)) {
                result.success(null)
                return
            }
            val method = call.argument<String>("method")!!
            if (method != "replaceCandidate" && method != "commitSpace") committedWord = null
            handleCall(MethodCall(method, call.argument<Any>("value")), result)
            return
        }
        when (call.method) {
            "editorCommand" -> {
                val cmd = call.argument<String>("command") ?: ""
                val extend = call.argument<Boolean>("extendSelection") ?: false
                if (cmd.isNotEmpty()) handleEditorCommand(cmd, extend)
            }
            "replaceCandidate" -> {
                val id = call.argument<Number>("generation")?.toLong()
                val replacement = call.argument<String>("replacement")
                result.success(ic != null && id != null && replacement != null &&
                    runCatching { replaceCandidate(ic, id, replacement) }.getOrDefault(false))
                return
            }
            "commitSpace" -> {
                val id = call.argument<Number>("generation")!!.toLong()
                val word = committedWord
                val text = call.argument<String>("text")!!
                val period = call.argument<String>("period")!!
                if (ic != null && text == " " && !privateContext &&
                    word?.precedesSecondSpace(id, SystemClock.uptimeMillis()) == true) {
                    val replaced = runCatching { replaceCandidate(ic, word.generation, period) }.getOrNull()
                    val safeToAppend = replaced == false && runCatching {
                        val state = ic.getExtractedText(ExtractedTextRequest().apply { hintMaxChars = 160 }, 0)
                        word.matchesCursor(state?.startOffset, state?.selectionStart, state?.selectionEnd,
                            readLeftContext()) && ic.getSelectedText(0).isNullOrEmpty()
                    }.getOrDefault(false)
                    if (!safeToAppend) {
                        result.success(null)
                        return
                    }
                }
                committedWord = null
                composition.reset()
                if (ic != null) {
                    val selected = if (privateContext) "" else ic.getSelectedText(0)?.toString().orEmpty()
                    if (ic.commitText(text, 1) && !privateContext) {
                        recordEditOp(deleted = selected, inserted = text)
                        if (selected.isEmpty()) {
                            committedWord = CommittedWord(id, " ", SystemClock.uptimeMillis())
                        }
                    }
                }
            }
            "commitText", "commitCandidate" -> {
                composition.reset()
                val candidate = call.method == "commitCandidate"
                val text = if (candidate) call.argument<String>("text")!! else call.arguments as String
                if (ic != null) {
                    val selected = if (privateContext) "" else ic.getSelectedText(0)?.toString().orEmpty()
                    if (ic.commitText(text, 1)) {
                        recordEditOp(deleted = selected, inserted = text)
                        if (candidate && !privateContext && selected.isEmpty() && text.length in 1..48) {
                            committedWord = CommittedWord(call.argument<Number>("generation")!!.toLong(),
                                text, SystemClock.uptimeMillis())
                        }
                    }
                }
            }
            "commitSmsCode" -> {
                val code = call.arguments as? String
                if (!code.isNullOrEmpty()) commitSmsCodeSafely(code)
            }
            "setComposingText" -> {
                val text = call.arguments as String
                if (currentPolicy.password) { result.success(null); return }
                composition.preview(text.isNotEmpty())
                ic?.setComposingText(text, 1)
            }
            "deleteSurroundingText" -> {
                if (ic == null) {
                    result.success(mapOf("deleted" to false, "hasMore" to false))
                    return
                }
                val before = call.argument<Int>("before") ?: 1
                val after = call.argument<Int>("after") ?: 0
                result.success(deleteSurroundingWithStatus(ic, before, after))
                return
            }
            "clearAllText" -> if (!currentPolicy.password) clearEntireInputField()
            "getTextBeforeCursor" -> {
                result.success(if (privateContext) null else ic?.getTextBeforeCursor(call.arguments as Int, 0)?.toString())
                return
            }
            "performEditorAction" -> {
                val steps = call.argument<Int>("cursorSteps")
                if (steps != null) {
                    val extracted = if (privateContext) null else ic?.getExtractedText(ExtractedTextRequest(), 0)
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
            "editClipboardItem" -> {
                val id = call.arguments as? String
                if (id != null) {
                    startActivity(Intent(this, ClipboardEditActivity::class.java).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        putExtra("id", id)
                    })
                }
            }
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
                    val prevResize = resizeEditing
                    val prevFullHw = handwritingFullScreen
                    resizeEditing = (args["resizeEditing"] as? Boolean) ?: false
                    handwritingFullScreen = (args["handwritingFullScreen"] as? Boolean) ?: false
                    (args["handwritingDockHeightDp"] as? Number)?.toFloat()?.let { dock ->
                        if (dock.isFinite()) handwritingDockHeightDp = dock.coerceIn(96f, 320f)
                    }
                    sessionDockOverride = (args["sessionDockOverride"] as? Boolean) ?: false
                    val geomMap = args["geometry"] as? Map<*, *>
                    if (geomMap != null) {
                        activeGeometry = NativeOrientationGeometry.fromMap(geomMap, landscape)
                    }
                    applyWindowLayout()
                    if (prevResize != resizeEditing || prevFullHw != handwritingFullScreen) {
                        rootContainer?.post {
                            if (rootContainer != null && keyboard != null) {
                                triggerImmediateRelayout()
                            }
                        }
                    }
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
        endViewSession()
        BoximeSettingsStore.removeListener(settingsListener)
        channel.setMethodCallHandler(null)
        keyboard?.detachFromFlutterEngine()
        keyboard = null
        rootContainer = null
        engine.lifecycleChannel.appIsDetached()
        super.onDestroy()
    }
}
