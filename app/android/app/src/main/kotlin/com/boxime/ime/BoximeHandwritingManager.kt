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
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.Executors

/** Optional Google Digital Ink backend. Stroke lookup only needs the local Rime directory. */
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
        } catch (_: Exception) {
            lastError = "无法加载中文手写模型，可使用离线笔画"
        } catch (_: LinkageError) {
            lastError = "此设备缺少中文手写服务，可使用离线笔画"
        }
    }

    fun attachChannel(messenger: BinaryMessenger): AutoCloseable {
        val channel = MethodChannel(messenger, CHANNEL_NAME)
        channels.add(channel)
        channel.setMethodCallHandler { call, result ->
            try {
                handleCall(call, result)
            } catch (_: Exception) {
                unavailable(result)
            } catch (_: LinkageError) {
                unavailable(result)
            }
        }
        return AutoCloseable {
            channels.remove(channel)
            channel.setMethodCallHandler(null)
        }
    }

    private fun handleCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getStrokeRoot" -> worker.execute {
                val path = runCatching {
                    BoximeSchemeManager.awaitSeedIfInitialized()
                    BoximeSchemeManager.schemeDir().absolutePath
                }.getOrNull()
                mainHandler.post { result.success(path) }
            }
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
                worker.execute {
                    val pinyin = toTonePinyin(text)
                    mainHandler.post { result.success(pinyin) }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun unavailable(result: MethodChannel.Result) {
        downloading = false
        lastReady = false
        lastError = "中文手写服务不可用，可切换至离线笔画"
        broadcastStatus(buildStatusMap())
        result.error("unavailable", lastError, null)
    }

    // The ML Kit storage layout is private and may differ across devices or SDK versions.
    private fun buildStatusMap(): Map<String, Any?> = mapOf(
        "ready" to lastReady,
        "downloading" to downloading,
        "modelTag" to MODEL_TAG,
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

    private var revision = 0L

    private fun queryStatus(forceBroadcast: Boolean, callback: (Map<String, Any?>) -> Unit) {
        fun publish() {
            val status = buildStatusMap()
            callback(status)
            if (forceBroadcast) broadcastStatus(status)
        }
        val m = model ?: return publish()
        val expected = revision
        try {
            RemoteModelManager.getInstance().isModelDownloaded(m).addOnCompleteListener { task ->
                if (revision == expected) {
                    lastReady = task.isSuccessful && task.result == true
                    if (lastReady) lastError = null
                    if (!task.isSuccessful) lastError = "无法检测手写模型，可使用离线笔画"
                }
                publish()
            }
        } catch (_: Exception) {
            lastError = "无法连接手写服务，可使用离线笔画"
            lastReady = false
            publish()
        } catch (_: LinkageError) {
            lastError = "此设备缺少手写服务，可使用离线笔画"
            lastReady = false
            publish()
        }
    }

    private fun downloadModel(result: MethodChannel.Result) {
        val m = model
        if (m == null || downloading) return result.success(buildStatusMap())
        downloading = true
        revision++
        lastError = null
        broadcastStatus(buildStatusMap())
        RemoteModelManager.getInstance().download(m, DownloadConditions.Builder().build())
            .addOnCompleteListener { task ->
                revision++
                downloading = false
                if (task.isSuccessful) {
                    resetRecognizer()
                    queryStatus(forceBroadcast = true) { status -> result.success(status) }
                } else {
                    lastError = "下载失败，请检查网络或使用离线笔画"
                    broadcastStatus(buildStatusMap())
                    result.success(buildStatusMap())
                }
            }
    }

    private fun deleteModel(result: MethodChannel.Result) {
        val m = model
        if (m == null || downloading) return result.success(buildStatusMap())
        resetRecognizer()
        revision++
        RemoteModelManager.getInstance().deleteDownloadedModel(m).addOnCompleteListener { task ->
            revision++
            if (task.isSuccessful) {
                lastReady = false
                lastError = null
            } else {
                lastError = "无法删除模型，请稍后重试"
            }
            broadcastStatus(buildStatusMap())
            result.success(buildStatusMap())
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
            .addOnFailureListener {
                lastError = "手写识别失败，可切换至离线笔画"
                broadcastStatus(buildStatusMap())
                result.error("recognition", lastError, null)
            }
            .addOnCanceledListener {
                result.error("cancelled", "手写识别已取消", null)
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
