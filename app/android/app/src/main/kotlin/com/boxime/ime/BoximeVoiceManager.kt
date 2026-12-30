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
import android.util.Log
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
import org.apache.commons.compress.archivers.tar.TarArchiveInputStream
import org.apache.commons.compress.compressors.bzip2.BZip2CompressorInputStream
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.ln1p
import kotlin.math.min
import kotlin.math.sqrt

/**
 * Offline streaming ASR manager powered by Sherpa-ONNX Zipformer Transducer.
 * Model files are strictly checked on disk (never cached falsely) and live under
 * `<externalFilesDir>/model/speech/` or `<filesDir>/model/speech/`.
 */
object BoximeVoiceManager {
    private const val TAG = "BoximeVoice"
    private const val CHANNEL_NAME = "com.boxime.ime/voice"
    private const val SAMPLE_RATE = 16000
    private const val MODEL_ARCHIVE_URL =
        "https://github.com/k2fsa/sherpa-onnx/releases/download/asr-models/" +
            "sherpa-onnx-streaming-zipformer-bilingual-zh-en-2023-02-20.tar.bz2"

    private data class ResolvedSpeechModel(
        val dir: File,
        val tokens: File,
        val encoder: File,
        val decoder: File,
        val joiner: File,
        val totalBytes: Long,
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioWorker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "boxime-voice-io").apply { isDaemon = true }
    }
    private val channels = CopyOnWriteArraySet<MethodChannel>()

    @Volatile
    private var appContext: Context? = null

    @Volatile
    private var recognizer: OnlineRecognizer? = null

    @Volatile
    private var loadedModelDir: String? = null

    @Volatile
    private var downloading: Boolean = false

    @Volatile
    private var downloadProgress: Double = 0.0

    @Volatile
    private var lastError: String? = null

    private val listening = AtomicBoolean(false)
    private val commitOnStop = AtomicBoolean(true)

    @Volatile
    private var recordThread: Thread? = null

    fun init(context: Context) {
        if (appContext != null) return
        appContext = context.applicationContext
    }

    fun hasAudioPermission(context: Context? = appContext): Boolean {
        val ctx = context ?: return false
        return ContextCompat.checkSelfPermission(
            ctx,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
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

    fun notifyPermissionChanged() {
        broadcastStatus()
    }

    private fun primaryModelDir(): File {
        val ctx = checkNotNull(appContext)
        val base = ctx.getExternalFilesDir(null) ?: ctx.filesDir
        return File(base, "model/speech")
    }

    private fun candidateModelDirs(): List<File> {
        val ctx = appContext ?: return emptyList()
        val roots = ArrayList<File>(4)
        ctx.getExternalFilesDir(null)?.let { roots.add(File(it, "model/speech")) }
        roots.add(File(ctx.filesDir, "model/speech"))
        val expanded = ArrayList<File>(6)
        for (root in roots) {
            expanded.add(root)
            if (root.isDirectory) {
                root.listFiles()?.filter { it.isDirectory }?.forEach { expanded.add(it) }
            }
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
        for (dir in candidateModelDirs()) {
            if (!dir.isDirectory) continue
            val files = dir.listFiles() ?: continue
            val tokens = files.firstOrNull {
                it.isFile && it.length() > 64L && it.name.equals("tokens.txt", ignoreCase = true)
            } ?: continue
            val encoder = pickModelFile(files, "encoder") ?: continue
            val decoder = pickModelFile(files, "decoder") ?: continue
            val joiner = pickModelFile(files, "joiner") ?: continue
            val total = tokens.length() + encoder.length() + decoder.length() + joiner.length()
            return ResolvedSpeechModel(dir, tokens, encoder, decoder, joiner, total)
        }
        return null
    }

    fun statusMap(): Map<String, Any?> {
        val found = probeModelOnDisk()
        return mapOf(
            "permissionGranted" to hasAudioPermission(),
            "modelReady" to (found != null),
            "downloading" to downloading,
            "downloadProgress" to downloadProgress,
            "listening" to listening.get(),
            "modelDir" to (found?.dir?.absolutePath ?: primaryModelDir().absolutePath),
            "diskBytes" to (found?.totalBytes ?: 0L),
            "provider" to if (found != null) "sherpa-onnx" else "",
            "error" to lastError,
        )
    }

    private fun broadcastStatus() {
        val map = statusMap()
        mainHandler.post {
            for (ch in channels) {
                try {
                    ch.invokeMethod("voiceStatusChanged", map)
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun broadcastEvent(event: Map<String, Any?>) {
        mainHandler.post {
            for (ch in channels) {
                try {
                    ch.invokeMethod("voiceEvent", event)
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun handleCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getStatus" -> result.success(statusMap())
            "requestPermission" -> {
                val ctx = appContext
                if (ctx != null && !hasAudioPermission(ctx)) {
                    val intent = Intent(ctx, MainActivity::class.java).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                        putExtra(MainActivity.EXTRA_ACTION, MainActivity.ACTION_REQUEST_AUDIO_PERMISSION)
                    }
                    ctx.startActivity(intent)
                }
                result.success(hasAudioPermission())
            }
            "downloadModel" -> {
                startModelDownload()
                result.success(statusMap())
            }
            "deleteModel" -> {
                stopListening(commit = false)
                ioWorker.execute {
                    releaseRecognizer()
                    for (dir in candidateModelDirs()) {
                        if (dir.exists()) {
                            dir.deleteRecursively()
                        }
                    }
                    lastError = null
                    broadcastStatus()
                    mainHandler.post { result.success(statusMap()) }
                }
            }
            "startListening" -> {
                val silenceMs = (call.argument<Number>("silenceTimeoutMs")?.toLong() ?: 2500L)
                    .coerceIn(1000L, 10000L)
                val autoStop = call.argument<Boolean>("autoStopOnSilence") ?: true
                val autoPunct = call.argument<Boolean>("autoPunctuation") ?: true
                startListening(silenceMs, autoStop, autoPunct)
                result.success(listening.get())
            }
            "stopListening" -> {
                val commit = call.argument<Boolean>("commit") ?: true
                stopListening(commit = commit)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun startModelDownload() {
        if (downloading) return
        downloading = true
        downloadProgress = 0.0
        lastError = null
        broadcastStatus()
        ioWorker.execute {
            val targetDir = primaryModelDir()
            val tmpArchive = File(targetDir.parentFile ?: targetDir, "speech_model.tmp.tar.bz2")
            try {
                targetDir.mkdirs()
                val conn = (URL(MODEL_ARCHIVE_URL).openConnection() as HttpURLConnection).apply {
                    connectTimeout = 15000
                    readTimeout = 30000
                    instanceFollowRedirects = true
                }
                conn.connect()
                if (conn.responseCode !in 200..299) {
                    throw IllegalStateException("HTTP ${conn.responseCode}")
                }
                val contentLen = conn.contentLengthLong.coerceAtLeast(1L)
                var readTotal = 0L
                var lastEmit = 0L
                conn.inputStream.use { input ->
                    FileOutputStream(tmpArchive).use { out ->
                        val buf = ByteArray(64 * 1024)
                        while (true) {
                            val n = input.read(buf)
                            if (n <= 0) break
                            out.write(buf, 0, n)
                            readTotal += n
                            val now = System.currentTimeMillis()
                            if (now - lastEmit >= 250L) {
                                lastEmit = now
                                downloadProgress = (readTotal.toDouble() / contentLen).coerceIn(0.0, 0.85)
                                broadcastStatus()
                            }
                        }
                    }
                }
                downloadProgress = 0.88
                broadcastStatus()

                // Extract only required runtime files (tokens.txt + int8 transducer weights).
                val staging = File(targetDir.parentFile ?: targetDir, "speech_staging")
                if (staging.exists()) staging.deleteRecursively()
                staging.mkdirs()
                FileInputStream(tmpArchive).use { fis ->
                    BufferedInputStream(fis, 64 * 1024).use { bis ->
                        BZip2CompressorInputStream(bis).use { bzis ->
                            TarArchiveInputStream(bzis).use { tis ->
                                while (true) {
                                    val entry = tis.nextEntry ?: break
                                    if (entry.isDirectory) continue
                                    val baseName = File(entry.name).name
                                    val keep = baseName.equals("tokens.txt", ignoreCase = true) ||
                                        (baseName.endsWith(".onnx", ignoreCase = true) &&
                                            baseName.contains("int8", ignoreCase = true))
                                    if (!keep) continue
                                    val outFile = File(staging, baseName)
                                    FileOutputStream(outFile).use { fos ->
                                        tis.copyTo(fos, 64 * 1024)
                                    }
                                }
                            }
                        }
                    }
                }
                if (targetDir.exists()) targetDir.deleteRecursively()
                if (!staging.renameTo(targetDir)) {
                    staging.copyRecursively(targetDir, overwrite = true)
                    staging.deleteRecursively()
                }
                tmpArchive.delete()
                releaseRecognizer()
                val verified = probeModelOnDisk()
                if (verified == null) {
                    throw IllegalStateException("模型文件解压不完整")
                }
                downloadProgress = 1.0
                lastError = null
            } catch (e: Exception) {
                Log.e(TAG, "Speech model download failed", e)
                tmpArchive.delete()
                lastError = e.localizedMessage ?: "语音模型下载失败"
            } finally {
                downloading = false
                broadcastStatus()
            }
        }
    }

    @Synchronized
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

    @Synchronized
    private fun releaseRecognizer() {
        try {
            recognizer?.release()
        } catch (_: Exception) {
        }
        recognizer = null
        loadedModelDir = null
    }

    @SuppressLint("MissingPermission")
    private fun startListening(
        silenceTimeoutMs: Long,
        autoStopOnSilence: Boolean,
        autoPunctuation: Boolean,
    ) {
        if (listening.get()) return
        if (!hasAudioPermission()) {
            lastError = "未授予麦克风权限"
            broadcastEvent(mapOf("type" to "error", "code" to "permission_denied", "message" to lastError))
            broadcastStatus()
            return
        }
        val model = probeModelOnDisk()
        if (model == null) {
            lastError = "尚未安装离线语音模型"
            broadcastEvent(mapOf("type" to "error", "code" to "model_missing", "message" to lastError))
            broadcastStatus()
            return
        }

        lastError = null
        commitOnStop.set(true)
        listening.set(true)
        broadcastStatus()

        recordThread = Thread({
            var recorder: AudioRecord? = null
            var stream: com.k2fsa.sherpa.onnx.OnlineStream? = null
            val committedSegments = StringBuilder()
            var currentSegment = ""
            try {
                val rec = ensureRecognizer(model)
                stream = rec.createStream("")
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
                recorder.startRecording()
                broadcastEvent(mapOf("type" to "started"))

                val frameLen = 640 // 40ms @ 16kHz
                val pcm = ShortArray(frameLen)
                val floats = FloatArray(frameLen)
                var lastSpeechMs = System.currentTimeMillis()
                var heardAnySpeech = false
                var lastEmittedText = ""

                while (listening.get()) {
                    val n = recorder.read(pcm, 0, frameLen)
                    if (n <= 0) continue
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
                    broadcastEvent(mapOf("type" to "level", "rms" to level.toDouble(), "bands" to bands))

                    val now = System.currentTimeMillis()
                    if (rms > 0.015f) {
                        lastSpeechMs = now
                        heardAnySpeech = true
                    }

                    val chunk = if (n == frameLen) floats else floats.copyOf(n)
                    stream.acceptWaveform(chunk, SAMPLE_RATE)
                    while (rec.isReady(stream)) {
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
                        broadcastEvent(mapOf("type" to "partial", "text" to preview))
                    }

                    if (autoStopOnSilence && heardAnySpeech && now - lastSpeechMs >= silenceTimeoutMs) {
                        listening.set(false)
                        break
                    }
                }

                // Flush tail frames when stopping normally.
                if (commitOnStop.get()) {
                    stream.inputFinished()
                    while (rec.isReady(stream)) {
                        rec.decode(stream)
                    }
                    val tail = rec.getResult(stream).text.trim()
                    if (tail.isNotEmpty()) {
                        appendSegment(committedSegments, tail, autoPunctuation, isFinal = true)
                    }
                    val finalText = committedSegments.toString().trim()
                    broadcastEvent(mapOf("type" to "final", "text" to finalText))
                } else {
                    broadcastEvent(mapOf("type" to "cancelled"))
                }
            } catch (e: Exception) {
                Log.e(TAG, "Voice recognition error", e)
                lastError = e.localizedMessage ?: "语音识别出错"
                broadcastEvent(mapOf("type" to "error", "code" to "runtime", "message" to lastError))
            } finally {
                listening.set(false)
                try {
                    recorder?.stop()
                } catch (_: Exception) {
                }
                try {
                    recorder?.release()
                } catch (_: Exception) {
                }
                try {
                    stream?.release()
                } catch (_: Exception) {
                }
                broadcastStatus()
            }
        }, "boxime-voice-rec").also {
            it.isDaemon = true
            it.start()
        }
    }

    fun stopListening(commit: Boolean) {
        commitOnStop.set(commit)
        listening.set(false)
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
