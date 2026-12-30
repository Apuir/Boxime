package com.boxime.ime

import android.content.Context
import android.icu.text.Transliterator
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.google.mlkit.common.model.DownloadConditions
import com.google.mlkit.common.model.RemoteModelManager
import com.google.mlkit.vision.digitalink.recognition.DigitalInkRecognition
import com.google.mlkit.vision.digitalink.recognition.DigitalInkRecognitionModel
import com.google.mlkit.vision.digitalink.recognition.DigitalInkRecognitionModelIdentifier
import com.google.mlkit.vision.digitalink.recognition.DigitalInkRecognizer
import com.google.mlkit.vision.digitalink.recognition.DigitalInkRecognizerOptions
import com.google.mlkit.vision.digitalink.recognition.Ink
import com.google.mlkit.vision.digitalink.recognition.RecognitionContext
import com.google.mlkit.vision.digitalink.recognition.WritingArea
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.Executors

/**
 * Encapsulates Google ML Kit Digital Ink Recognition (zh-Hani-CN) with honest
 * on-disk model verification and tone-marked Mandarin pinyin lookup for every
 * recognized candidate.
 */
object BoximeHandwritingManager {
    private const val TAG = "BoximeHandwriting"
    private const val CHANNEL_NAME = "com.boxime.ime/handwriting"
    private const val MODEL_TAG = "zh-Hani-CN"

    private val mainHandler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "boxime-hw").apply { isDaemon = true }
    }
    private val channels = CopyOnWriteArraySet<MethodChannel>()

    @Volatile
    private var appContext: Context? = null

    @Volatile
    private var model: DigitalInkRecognitionModel? = null

    @Volatile
    private var recognizer: DigitalInkRecognizer? = null

    @Volatile
    private var downloading: Boolean = false

    @Volatile
    private var lastError: String? = null

    @Volatile
    private var lastReady: Boolean = false

    private val hanLatin: Transliterator? by lazy {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                Transliterator.getInstance("Han-Latin")
            } catch (e: Exception) {
                Log.w(TAG, "Han-Latin transliterator unavailable", e)
                null
            }
        } else {
            null
        }
    }

    fun init(context: Context) {
        if (appContext != null) return
        appContext = context.applicationContext
        try {
            val id = DigitalInkRecognitionModelIdentifier.fromLanguageTag(MODEL_TAG)
            if (id != null) {
                model = DigitalInkRecognitionModel.builder(id).build()
            } else {
                lastError = "不支持的模型标识：$MODEL_TAG"
            }
        } catch (e: Exception) {
            lastError = e.message
            Log.e(TAG, "Failed to initialize ML Kit model identifier", e)
        }
    }

    fun attachChannel(messenger: BinaryMessenger): AutoCloseable {
        val channel = MethodChannel(messenger, CHANNEL_NAME)
        channels.add(channel)
        channel.setMethodCallHandler { call, result -> handleCall(call, result) }
        return AutoCloseable {
            channels.remove(channel)
            channel.setMethodCallHandler(null)
        }
    }

    private fun handleCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getStatus" -> queryStatus(forceBroadcast = false) { status ->
                result.success(status)
            }
            "downloadModel" -> downloadModel(result)
            "deleteModel" -> deleteModel(result)
            "recognize" -> {
                @Suppress("UNCHECKED_CAST")
                val rawStrokes = call.argument<List<List<Map<String, Any>>>>("strokes")
                val width = (call.argument<Number>("width")?.toFloat() ?: 0f).coerceAtLeast(1f)
                val height = (call.argument<Number>("height")?.toFloat() ?: 0f).coerceAtLeast(1f)
                val preContext = call.argument<String>("preContext") ?: ""
                if (rawStrokes.isNullOrEmpty()) {
                    result.success(emptyList<Map<String, String>>())
                    return
                }
                recognizeStrokes(rawStrokes, width, height, preContext, result)
            }
            "lookupPinyin" -> {
                val text = call.argument<String>("text") ?: ""
                result.success(toTonePinyin(text))
            }
            else -> result.notImplemented()
        }
    }

    /**
     * Checks real files under ML Kit's private download directory so we never report
     * a stale "ready" state when model weights are absent from disk.
     */
    private fun diskModelBytes(): Long {
        val ctx = appContext ?: return 0L
        val root = File(ctx.filesDir, "mlkit_digital_ink_recognition")
        if (!root.exists()) return 0L
        var total = 0L
        fun walk(f: File) {
            if (f.isFile) {
                total += f.length()
            } else if (f.isDirectory) {
                f.listFiles()?.forEach(::walk)
            }
        }
        walk(root)
        return total
    }

    private fun buildStatusMap(ready: Boolean, bytes: Long): Map<String, Any?> = mapOf(
        "ready" to ready,
        "downloading" to downloading,
        "modelTag" to MODEL_TAG,
        "diskBytes" to bytes,
        "error" to lastError,
    )

    private fun broadcastStatus(status: Map<String, Any?>) {
        mainHandler.post {
            for (ch in channels) {
                try {
                    ch.invokeMethod("handwritingStatusChanged", status)
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun queryStatus(forceBroadcast: Boolean, callback: (Map<String, Any?>) -> Unit) {
        val m = model
        if (m == null) {
            val status = buildStatusMap(ready = false, bytes = 0L)
            callback(status)
            if (forceBroadcast) broadcastStatus(status)
            return
        }
        val bytes = diskModelBytes()
        RemoteModelManager.getInstance()
            .isModelDownloaded(m)
            .addOnSuccessListener { downloaded ->
                val verified = downloaded && bytes > 1024L
                lastReady = verified
                if (verified) lastError = null
                val status = buildStatusMap(ready = verified, bytes = bytes)
                callback(status)
                if (forceBroadcast) broadcastStatus(status)
            }
            .addOnFailureListener { e ->
                lastReady = false
                lastError = e.localizedMessage ?: "模型状态探测失败"
                val status = buildStatusMap(ready = false, bytes = bytes)
                callback(status)
                if (forceBroadcast) broadcastStatus(status)
            }
    }

    private fun downloadModel(result: MethodChannel.Result) {
        val m = model
        if (m == null) {
            result.success(buildStatusMap(ready = false, bytes = 0L))
            return
        }
        if (downloading) {
            result.success(buildStatusMap(ready = lastReady, bytes = diskModelBytes()))
            return
        }
        downloading = true
        lastError = null
        broadcastStatus(buildStatusMap(ready = false, bytes = diskModelBytes()))
        val conditions = DownloadConditions.Builder().build()
        RemoteModelManager.getInstance()
            .download(m, conditions)
            .addOnSuccessListener {
                downloading = false
                resetRecognizer()
                queryStatus(forceBroadcast = true) { status ->
                    result.success(status)
                }
            }
            .addOnFailureListener { e ->
                downloading = false
                lastReady = false
                lastError = e.localizedMessage ?: "下载失败，请检查网络或 Google Play 服务"
                val status = buildStatusMap(ready = false, bytes = diskModelBytes())
                broadcastStatus(status)
                result.success(status)
            }
    }

    private fun deleteModel(result: MethodChannel.Result) {
        val m = model
        if (m == null) {
            result.success(buildStatusMap(ready = false, bytes = 0L))
            return
        }
        resetRecognizer()
        RemoteModelManager.getInstance()
            .deleteDownloadedModel(m)
            .addOnSuccessListener {
                lastReady = false
                lastError = null
                val status = buildStatusMap(ready = false, bytes = diskModelBytes())
                broadcastStatus(status)
                result.success(status)
            }
            .addOnFailureListener { e ->
                lastError = e.localizedMessage ?: "删除模型失败"
                val status = buildStatusMap(ready = lastReady, bytes = diskModelBytes())
                broadcastStatus(status)
                result.success(status)
            }
    }

    @Synchronized
    private fun ensureRecognizer(): DigitalInkRecognizer? {
        recognizer?.let { return it }
        val m = model ?: return null
        val options = DigitalInkRecognizerOptions.builder(m).build()
        return DigitalInkRecognition.getClient(options).also { recognizer = it }
    }

    @Synchronized
    private fun resetRecognizer() {
        try {
            recognizer?.close()
        } catch (_: Exception) {
        }
        recognizer = null
    }

    private fun recognizeStrokes(
        rawStrokes: List<List<Map<String, Any>>>,
        width: Float,
        height: Float,
        preContext: String,
        result: MethodChannel.Result,
    ) {
        val m = model
        if (m == null) {
            result.success(emptyList<Map<String, String>>())
            return
        }
        val inkBuilder = Ink.builder()
        for (stroke in rawStrokes) {
            if (stroke.isEmpty()) continue
            val sb = Ink.Stroke.builder()
            for (pt in stroke) {
                val x = (pt["x"] as? Number)?.toFloat() ?: continue
                val y = (pt["y"] as? Number)?.toFloat() ?: continue
                val t = (pt["t"] as? Number)?.toLong() ?: System.currentTimeMillis()
                sb.addPoint(Ink.Point.create(x, y, t))
            }
            inkBuilder.addStroke(sb.build())
        }
        val ink = inkBuilder.build()
        if (ink.strokes.isEmpty()) {
            result.success(emptyList<Map<String, String>>())
            return
        }

        val rec = ensureRecognizer()
        if (rec == null) {
            result.success(emptyList<Map<String, String>>())
            return
        }

        val ctx = RecognitionContext.builder()
            .setWritingArea(WritingArea(width, height))
            .setPreContext(preContext.takeLast(12))
            .build()

        rec.recognize(ink, ctx)
            .addOnSuccessListener { recResult ->
                worker.execute {
                    val seen = LinkedHashSet<String>()
                    val items = ArrayList<Map<String, String>>(12)
                    for (cand in recResult.candidates) {
                        val text = cand.text.trim()
                        if (text.isEmpty() || !seen.add(text)) continue
                        items.add(
                            mapOf(
                                "text" to text,
                                "pinyin" to toTonePinyin(text),
                            )
                        )
                        if (items.size >= 15) break
                    }
                    mainHandler.post { result.success(items) }
                }
            }
            .addOnFailureListener { e ->
                Log.w(TAG, "ML Kit recognition failed: ${e.message}")
                lastError = e.localizedMessage
                result.success(emptyList<Map<String, String>>())
            }
    }

    private fun containsCjk(text: String): Boolean {
        var i = 0
        while (i < text.length) {
            val cp = text.codePointAt(i)
            val isHan = (cp in 0x3400..0x4DBF) ||
                (cp in 0x4E00..0x9FFF) ||
                (cp in 0xF900..0xFAFF) ||
                (cp in 0x20000..0x2CEAF)
            if (isHan) return true
            i += Character.charCount(cp)
        }
        return false
    }

    /**
     * Converts Chinese characters to tone-marked Mandarin pinyin (e.g. "饕" -> "tāo",
     * "中国" -> "zhōng guó") via Android Framework ICU Han-Latin transliterator.
     */
    fun toTonePinyin(text: String): String {
        if (text.isEmpty() || !containsCjk(text)) return ""
        val tr = hanLatin ?: return ""
        return try {
            tr.transliterate(text)
                .trim()
                .replace(Regex("\\s+"), " ")
        } catch (_: Exception) {
            ""
        }
    }
}
