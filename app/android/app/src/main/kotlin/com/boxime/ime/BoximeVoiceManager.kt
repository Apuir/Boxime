package com.boxime.ime

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import android.app.Activity
import android.media.AudioManager
import android.os.SystemClock
import android.view.ViewTreeObserver
import androidx.core.content.ContextCompat
import com.k2fsa.sherpa.onnx.EndpointConfig
import com.k2fsa.sherpa.onnx.EndpointRule
import com.k2fsa.sherpa.onnx.FeatureConfig
import com.k2fsa.sherpa.onnx.OnlineModelConfig
import com.k2fsa.sherpa.onnx.OnlineRecognizer
import com.k2fsa.sherpa.onnx.OnlineRecognizerConfig
import com.k2fsa.sherpa.onnx.OnlineTransducerModelConfig
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.ln1p
import kotlin.math.min
import kotlin.math.sqrt

object BoximeVoiceManager {
    private const val CHANNEL_NAME = "com.boxime.ime/voice"
    private const val SAMPLE_RATE = 16000
    private const val REQUEST_IMPORT = 0x5350
    private const val MODEL_ARCHIVE_URL =
        "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/" + SpeechModelStore.ARCHIVE_NAME

    private data class ResolvedSpeechModel(
        val dir: File,
        val tokens: File,
        val encoder: File,
        val decoder: File,
        val joiner: File,
        val totalBytes: Long,
        val managed: Boolean,
    )

    private class Capture(
        val owner: MethodChannel, val id: Long, val window: VoiceWindow, val token: Long,
    ) {
        fun canRecord() = !stop && window.permits(token)

        @Volatile var stop = false
        @Volatile var cancel = false
        @Volatile var recording = false
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    // Model loads, replacement, stream decoding and native releases must never overlap.
    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "boxime-voice").apply { isDaemon = true }
    }
    private val imeWindow = VoiceWindow()
    private val channels = mutableMapOf<MethodChannel, VoiceWindow>()
    private lateinit var appContext: Context
    private val store by lazy { SpeechModelStore(File(appContext.filesDir, "model/speech-managed")) }

    private var recognizer: OnlineRecognizer? = null
    private var loadedModelDir: String? = null
    @Volatile private var model: ResolvedSpeechModel? = null
    @Volatile private var downloading = false
    @Volatile private var downloadProgress = 0.0
    @Volatile private var lastError: String? = null
    @Volatile private var active: Capture? = null

    fun init(context: Context) {
        if (::appContext.isInitialized) return
        appContext = context.applicationContext
    }

    fun hasAudioPermission(context: Context = appContext): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    fun updateImeWindow(visible: Boolean, allowed: Boolean, reset: Boolean) {
        updateWindow(imeWindow, visible, allowed, reset)
    }

    private fun updateWindow(window: VoiceWindow, visible: Boolean, allowed: Boolean, reset: Boolean = false) {
        if (window.update(visible, allowed, reset) && active?.window === window) {
            stopListening(commit = false)
        }
    }

    fun attachChannel(messenger: BinaryMessenger, activity: Activity? = null): AutoCloseable {
        val channel = MethodChannel(messenger, CHANNEL_NAME)
        val window = if (activity == null) imeWindow else VoiceWindow()
        val decor = activity?.window?.decorView
        val focus = ViewTreeObserver.OnWindowFocusChangeListener { focused ->
            updateWindow(window, focused, allowed = true)
        }
        if (decor != null) {
            updateWindow(window, decor.hasWindowFocus(), allowed = true)
            decor.viewTreeObserver.addOnWindowFocusChangeListener(focus)
        }
        channels[channel] = window
        channel.setMethodCallHandler { call, result -> handleCall(call, result, channel, activity, window) }
        return AutoCloseable {
            if (active?.owner === channel) stopListening(commit = false)
            decor?.viewTreeObserver?.takeIf { it.isAlive }?.removeOnWindowFocusChangeListener(focus)
            channels.remove(channel)
            channel.setMethodCallHandler(null)
        }
    }

    fun notifyPermissionChanged() {
        if (!hasAudioPermission()) stopListening(commit = false)
        broadcastStatus()
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_IMPORT) return false
        val uri = data?.data
        if (resultCode == Activity.RESULT_OK && uri != null) {
            changeModel {
                checkNotNull(appContext.contentResolver.openInputStream(uri)).use { install(it) }
            }
        }
        return true
    }

    private fun candidateModelDirs(): List<File> {
        val expanded = arrayListOf(store.current())
        for (base in listOfNotNull(appContext.getExternalFilesDir(null), appContext.filesDir)) {
            val root = File(base, "model/speech")
            expanded.add(root)
            root.listFiles()?.filterTo(expanded) { it.isDirectory }
        }
        return expanded
    }

    private fun pickModelFile(files: Array<File>, keyword: String): File? {
        val matches = files.filter {
            it.isFile && it.length() > 1024L &&
                it.name.endsWith(".onnx", ignoreCase = true) &&
                it.name.contains(keyword, ignoreCase = true)
        }
        return matches.firstOrNull { it.name.contains("int8", ignoreCase = true) }
            ?: matches.firstOrNull()
    }

    private fun probeModelOnDisk(): ResolvedSpeechModel? {
        for ((index, dir) in candidateModelDirs().withIndex()) {
            if (!dir.isDirectory) continue
            val files = dir.listFiles() ?: continue
            val tokens = files.firstOrNull {
                it.isFile && it.length() > 64L && it.name.equals("tokens.txt", ignoreCase = true)
            } ?: continue
            val encoder = pickModelFile(files, "encoder") ?: continue
            val decoder = pickModelFile(files, "decoder") ?: continue
            val joiner = pickModelFile(files, "joiner") ?: continue
            val total = tokens.length() + encoder.length() + decoder.length() + joiner.length()
            return ResolvedSpeechModel(dir, tokens, encoder, decoder, joiner, total, index == 0)
        }
        return null
    }

    private fun refreshModel() {
        model = try {
            probeModelOnDisk()
        } catch (_: Exception) {
            lastError = "无法读取语音模型，请检查存储空间"
            null
        }
    }

    private fun statusMap(channel: MethodChannel): Map<String, Any?> {
        val found = model
        val session = active
        return mapOf(
            "permissionGranted" to hasAudioPermission(),
            "modelReady" to (found != null),
            "managed" to (found?.managed == true),
            "downloading" to downloading,
            "downloadProgress" to downloadProgress,
            "listening" to (session?.owner === channel && session.recording),
            "modelDir" to (found?.dir?.absolutePath ?: ""),
            "diskBytes" to (found?.totalBytes ?: 0L),
            "provider" to if (found != null) "sherpa-onnx" else "",
            "error" to lastError,
        )
    }

    private fun broadcastStatus() {
        mainHandler.post {
            for (channel in channels.keys) channel.invokeMethod("voiceStatusChanged", statusMap(channel))
        }
    }

    private fun emit(session: Capture, event: Map<String, Any?>) {
        // The settings engine must never receive IME transcription or microphone data.
        mainHandler.post {
            if (active === session && !session.cancel && session.window.permits(session.token) &&
                session.owner in channels) {
                session.owner.invokeMethod("voiceEvent", event + ("session" to session.id))
            }
        }
    }

    private fun handleCall(
        call: MethodCall, result: MethodChannel.Result, channel: MethodChannel, activity: Activity?,
        window: VoiceWindow,
    ) {
        when (call.method) {
            "getStatus" -> {
                // A delayed disk probe must not issue a ticket for the next editor.
                val token = window.token
                fun reply() = result.success(statusMap(channel) + ("window" to token))
                if (active != null || downloading) return reply()
                worker.execute {
                    refreshModel()
                    mainHandler.post { reply() }
                }
            }
            "requestPermission" -> {
                if (!hasAudioPermission()) {
                    val intent = Intent(appContext, MainActivity::class.java).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                        putExtra(MainActivity.EXTRA_ACTION, MainActivity.ACTION_REQUEST_AUDIO_PERMISSION)
                    }
                    appContext.startActivity(intent)
                }
                result.success(hasAudioPermission())
            }
            "importModel" -> {
                if (activity == null || downloading) {
                    return result.error("unavailable", "请在语音设置中选择模型包", null)
                }
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    type = "*/*"
                    addCategory(Intent.CATEGORY_OPENABLE)
                }
                try {
                    @Suppress("DEPRECATION")
                    activity.startActivityForResult(intent, REQUEST_IMPORT)
                    result.success(null)
                } catch (_: Exception) {
                    result.error("picker", "无法打开系统文件选择器", null)
                }
            }
            "downloadModel" -> {
                changeModel {
                    val connection = URL(MODEL_ARCHIVE_URL).openConnection() as HttpURLConnection
                    try {
                        connection.connectTimeout = 15_000
                        connection.readTimeout = 30_000
                        check(connection.responseCode == HttpURLConnection.HTTP_OK)
                        connection.inputStream.buffered().use { install(it) }
                    } finally {
                        connection.disconnect()
                    }
                }
                result.success(statusMap(channel))
            }
            "deleteModel" -> {
                changeModel { store.delete() }
                result.success(statusMap(channel))
            }
            "startListening" -> {
                val id = call.argument<Number>("session")?.toLong()
                    ?: return result.error("session", "语音会话已过期", null)
                val silenceMs = (call.argument<Number>("silenceTimeoutMs")?.toLong() ?: 2500L)
                    .coerceIn(1000L, 10000L)
                val autoStop = call.argument<Boolean>("autoStopOnSilence") ?: true
                val autoPunct = call.argument<Boolean>("autoPunctuation") ?: true
                if (downloading || active?.stop == false || !hasAudioPermission()) {
                    return result.error("busy", "请检查麦克风权限并等待模型安装完成", null)
                }
                val token = call.argument<Number>("window")?.toLong()
                if (token == null || !window.permits(token) || activity?.hasWindowFocus() == false ||
                    channels[channel] !== window) {
                    return result.error("window", "输入窗口已切换，请重新打开语音输入", null)
                }
                val session = Capture(channel, id, window, token)
                active = session
                lastError = null
                worker.execute { capture(session, silenceMs, autoStop, autoPunct) }
                result.success(true)
            }
            "stopListening" -> {
                val session = active
                val id = call.argument<Number>("session")?.toLong()
                if (session?.owner === channel && session.id == id) {
                    stopListening(commit = call.argument<Boolean>("commit") == true)
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun changeModel(action: () -> Unit) {
        if (downloading) return
        downloading = true
        downloadProgress = 0.0
        lastError = null
        stopListening(commit = false)
        broadcastStatus()
        worker.execute {
            try {
                releaseRecognizer()
                action()
            } catch (_: InvalidSpeechModel) {
                lastError = "模型校验失败，请选择完整的官方中英双语包"
            } catch (_: Exception) {
                lastError = "语音模型操作失败，请检查网络、文件权限和可用空间"
            } finally {
                refreshModel()
                downloading = false
                broadcastStatus()
            }
        }
    }

    private fun install(input: InputStream) {
        var lastEmit = 0L
        store.install(input) { progress ->
            downloadProgress = progress
            val now = SystemClock.elapsedRealtime()
            if (now - lastEmit > 250L) {
                lastEmit = now
                broadcastStatus()
            }
        }
    }

    private fun ensureRecognizer(model: ResolvedSpeechModel): OnlineRecognizer {
        val current = recognizer
        if (current != null && loadedModelDir == model.dir.absolutePath) {
            return current
        }
        releaseRecognizer()
        val config = OnlineRecognizerConfig(
            featConfig = FeatureConfig(sampleRate = SAMPLE_RATE, featureDim = 80),
            modelConfig = OnlineModelConfig(
                transducer = OnlineTransducerModelConfig(
                    encoder = model.encoder.absolutePath,
                    decoder = model.decoder.absolutePath,
                    joiner = model.joiner.absolutePath,
                ),
                tokens = model.tokens.absolutePath,
                numThreads = 4,
                debug = false,
                provider = "cpu",
            ),
            endpointConfig = EndpointConfig(
                rule1 = EndpointRule(false, 2.4f, 0f),
                rule2 = EndpointRule(true, 1.2f, 0f),
                rule3 = EndpointRule(false, 0f, 20f),
            ),
            enableEndpoint = true,
            decodingMethod = "greedy_search",
        )
        return OnlineRecognizer(assetManager = null, config = config).also {
            recognizer = it
            loadedModelDir = model.dir.absolutePath
        }
    }

    private fun releaseRecognizer() {
        try {
            recognizer?.release()
        } catch (_: Exception) {
        }
        recognizer = null
        loadedModelDir = null
    }

    @SuppressLint("MissingPermission")
    private fun capture(
        session: Capture,
        silenceTimeoutMs: Long,
        autoStopOnSilence: Boolean,
        autoPunctuation: Boolean,
    ) {
        var recorder: AudioRecord? = null
        var stream: com.k2fsa.sherpa.onnx.OnlineStream? = null
        val committedSegments = StringBuilder()
        var currentSegment: String
        var terminal = false
        var failure = "语音模型不可用，请重新检测或导入"
        try {
            if (!session.canRecord()) return
            refreshModel()
            val rec = ensureRecognizer(checkNotNull(model))
            stream = rec.createStream("")
            if (!session.canRecord()) return
            failure = "麦克风不可用，请检查权限或稍后重试"
            val audio = checkNotNull(appContext.getSystemService(AudioManager::class.java))
            check(hasAudioPermission() && audio.mode == AudioManager.MODE_NORMAL)
            val minBuf = AudioRecord.getMinBufferSize(
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT
            ).coerceAtLeast(SAMPLE_RATE / 5)
            recorder = AudioRecord(
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                minBuf * 2
            )
            if (recorder.state != AudioRecord.STATE_INITIALIZED) {
                throw IllegalStateException("麦克风初始化失败")
            }
            if (!session.canRecord()) return
            recorder.startRecording()
            check(recorder.recordingState == AudioRecord.RECORDSTATE_RECORDING)
            session.recording = true
            if (!session.canRecord()) return
            emit(session, mapOf("type" to "started"))
            broadcastStatus()

            val frameLen = 640 // 40ms @ 16kHz
            val pcm = ShortArray(frameLen)
            val floats = FloatArray(frameLen)
            var lastSpeechMs = SystemClock.elapsedRealtime()
            var heardAnySpeech = false
            var lastEmittedText = ""

            while (session.canRecord()) {
                if (audio.mode != AudioManager.MODE_NORMAL || !hasAudioPermission() ||
                    (android.os.Build.VERSION.SDK_INT >= 29 &&
                        recorder.activeRecordingConfiguration?.isClientSilenced == true)) {
                    failure = "通话或权限变化已中断录音"
                    error(failure)
                }
                val n = recorder.read(pcm, 0, frameLen, AudioRecord.READ_NON_BLOCKING)
                if (!session.canRecord()) break
                if (n == 0) {
                    Thread.sleep(20)
                    continue
                }
                check(n > 0)
                var sumSq = 0.0
                for (i in 0 until n) {
                    val v = pcm[i] / 32768.0f
                    floats[i] = v
                    sumSq += v * v
                }
                val rms = sqrt(sumSq / n).toFloat()
                val level = (ln1p((rms * 18.0).coerceAtLeast(0.0)) / ln1p(18.0))
                    .toFloat()
                    .coerceIn(0f, 1f)
                val bands = computeSpectrumBands(floats, n)
                emit(session, mapOf("type" to "level", "rms" to level.toDouble(), "bands" to bands))

                val now = SystemClock.elapsedRealtime()
                if (rms > 0.015f) {
                    lastSpeechMs = now
                    heardAnySpeech = true
                }

                val chunk = if (n == frameLen) floats else floats.copyOf(n)
                stream.acceptWaveform(chunk, SAMPLE_RATE)
                while (!session.cancel && rec.isReady(stream)) {
                    rec.decode(stream)
                }
                val rawSeg = rec.getResult(stream).text.trim()
                currentSegment = rawSeg
                if (rec.isEndpoint(stream)) {
                    if (rawSeg.isNotEmpty()) {
                        appendSegment(committedSegments, rawSeg, autoPunctuation, isFinal = false)
                        currentSegment = ""
                    }
                    rec.reset(stream)
                }

                val preview = buildCombinedText(committedSegments, currentSegment)
                if (preview != lastEmittedText) {
                    lastEmittedText = preview
                    emit(session, mapOf("type" to "partial", "text" to preview))
                }

                val timeout = if (heardAnySpeech) silenceTimeoutMs else 10_000L
                if (autoStopOnSilence && now - lastSpeechMs >= timeout) break
            }

            recorder.stop()
            session.recording = false
            broadcastStatus()
            if (!session.cancel) {
                stream.inputFinished()
                while (!session.cancel && rec.isReady(stream)) rec.decode(stream)
                val tail = rec.getResult(stream).text.trim()
                if (tail.isNotEmpty()) {
                    appendSegment(committedSegments, tail, autoPunctuation, isFinal = true)
                }
                terminal = true
                emit(session, mapOf("type" to "final", "text" to committedSegments.toString().trim()))
            }
        } catch (_: Exception) {
            terminal = true
            emit(session, mapOf("type" to "error", "message" to failure))
        } catch (_: LinkageError) {
            terminal = true
            emit(session, mapOf("type" to "error", "message" to "此设备缺少兼容的语音运行库"))
        } finally {
            if (session.recording) runCatching { recorder?.stop() }
            runCatching { recorder?.release() }
            runCatching { stream?.release() }
            session.recording = false
            mainHandler.post {
                if (active === session) {
                    if (session.cancel && session.owner in channels) {
                        session.owner.invokeMethod(
                            "voiceEvent", mapOf("type" to "cancelled", "session" to session.id),
                        )
                    } else if (!terminal && session.stop && session.owner in channels) {
                        // A quick release while the recognizer was still loading has no audio.
                        session.owner.invokeMethod(
                            "voiceEvent", mapOf("type" to "final", "session" to session.id, "text" to ""),
                        )
                    }
                    active = null
                    broadcastStatus()
                }
            }
        }
    }

    fun stopListening(commit: Boolean) {
        val session = active ?: return
        if (!commit) session.cancel = true
        session.stop = true
    }

    private fun appendSegment(
        out: StringBuilder,
        segment: String,
        autoPunctuation: Boolean,
        isFinal: Boolean,
    ) {
        val clean = segment.trim()
        if (clean.isEmpty()) return
        if (out.isNotEmpty()) {
            val prev = out[out.length - 1]
            if (autoPunctuation && !isPunctuation(prev)) {
                out.append(if (prev.code > 127) '，' else ' ')
            }
        }
        out.append(clean)
        if (isFinal && autoPunctuation && out.isNotEmpty() && !isPunctuation(out[out.length - 1])) {
            if (out.length >= 6 && out[out.length - 1].code > 127) {
                out.append('。')
            }
        }
    }

    private fun buildCombinedText(committed: StringBuilder, active: String): String {
        if (committed.isEmpty()) return active
        if (active.isEmpty()) return committed.toString()
        val sep = if (isPunctuation(committed[committed.length - 1])) "" else " "
        return "$committed$sep$active"
    }

    private fun isPunctuation(ch: Char): Boolean =
        ch in charArrayOf('，', '。', '！', '？', '、', ',', '.', '!', '?', '；', ';')

    /**
     * Lightweight 8-band Goertzel filterbank across speech frequencies (180 Hz .. 3600 Hz)
     * for smooth real-time spectrum bars without external FFT overhead.
     */
    private fun computeSpectrumBands(samples: FloatArray, len: Int): List<Double> {
        val n = min(len, 256)
        if (n <= 0) return List(8) { 0.0 }
        val freqs = doubleArrayOf(200.0, 400.0, 700.0, 1100.0, 1600.0, 2200.0, 2900.0, 3600.0)
        val out = ArrayList<Double>(8)
        for (f in freqs) {
            val coeff = 2.0 * cos(2.0 * PI * f / SAMPLE_RATE)
            var s0 = 0.0
            var s1 = 0.0
            var s2 = 0.0
            for (i in 0 until n) {
                s0 = samples[i] + coeff * s1 - s2
                s2 = s1
                s1 = s0
            }
            val power = (s1 * s1 + s2 * s2 - coeff * s1 * s2).coerceAtLeast(0.0)
            val mag = sqrt(power) / n
            val norm = (ln1p(mag * 42.0) / ln1p(42.0)).coerceIn(0.0, 1.0)
            out.add(norm)
        }
        return out
    }
}
