package com.boxime.ime

import android.app.Application
import android.system.Os
import android.util.Log
import com.k2fsa.sherpa.onnx.OnlineRecognizer
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import java.io.File

class BoximeApplication : Application() {
    companion object {
        const val IME_ENGINE = "boxime_ime_engine"
        private const val TAG = "BoximeApp"
    }

    private val bindings = mutableListOf<AutoCloseable>()

    override fun onCreate() {
        super.onCreate()
        BoximeSettingsStore.init(filesDir)
        BoximeFeedbackController.init(this)
        BoximeClipboardStore.init(this)
        BoximePhraseStore.init(filesDir)
        BoximeSmsCodeManager.init(this)
        BoximeHandwritingManager.init(this)
        BoximeVoiceManager.init(this)
        configureHexagonCdspPath()
        ensureAssetExtracted("boxime.bxlm")
        BoximeSchemeManager.init(this)

        val engine = FlutterEngine(this)
        val messenger = engine.dartExecutor.binaryMessenger
        // Bind all shared channels before executing imeMain so settings, clipboard,
        // phrases, SMS OTPs, handwriting, voice, and schemes hot-sync immediately.
        bindings += BoximeSettingsStore.attachChannel(messenger, origin = "ime")
        bindings += BoximeClipboardStore.attachChannel(messenger, origin = "ime")
        bindings += BoximePhraseStore.attachChannel(messenger, origin = "ime")
        bindings += BoximeSmsCodeManager.attachChannel(messenger)
        bindings += BoximeHandwritingManager.attachChannel(messenger)
        bindings += BoximeVoiceManager.attachChannel(messenger)
        bindings += BoximeSchemeManager.attachChannel(messenger)

        val bundle = FlutterInjector.instance().flutterLoader().findAppBundlePath()
        val extDir = getExternalFilesDir(null)?.absolutePath ?: ""
        val nativeLibDir = applicationInfo.nativeLibraryDir ?: ""
        val activeLexicon = BoximeSchemeManager.effectiveLexiconPath()
        val activeEmojiMap = BoximeSchemeManager.effectiveEmojiMapPath()
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(bundle, "imeMain"),
            listOf(filesDir.absolutePath, extDir, nativeLibDir, activeLexicon, activeEmojiMap)
        )
        FlutterEngineCache.getInstance().put(IME_ENGINE, engine)
    }

    /**
     * Stages externally pushed Hexagon v81 CDSP skeleton libraries into internal executable
     * storage and configures ADSP_LIBRARY_PATH so QNN HTP can load them on SM8850.
     */
    private fun configureHexagonCdspPath() {
        val internalCdsp = File(filesDir, "cdsp").apply { mkdirs() }
        val extBase = getExternalFilesDir(null)
        val candidates = listOfNotNull(
            extBase?.let { File(it, "model/cdsp") },
            extBase?.let { File(it, "model/ctx") },
            extBase?.let { File(it, "model/nwp") },
        )
        for (dir in candidates) {
            if (!dir.isDirectory) continue
            dir.listFiles()?.forEach { src ->
                if (src.isFile && src.name.endsWith(".so")) {
                    val dst = File(internalCdsp, src.name)
                    if (!dst.isFile || dst.length() != src.length()) {
                        try {
                            src.copyTo(dst, overwrite = true)
                            dst.setReadable(true, false)
                            dst.setExecutable(true, false)
                        } catch (e: Exception) {
                            Log.w(TAG, "Failed to stage CDSP library ${src.name}", e)
                        }
                    }
                }
            }
        }
        val nativeDir = applicationInfo.nativeLibraryDir ?: ""
        val searchPath = listOf(
            internalCdsp.absolutePath,
            nativeDir,
            "/vendor/dsp/cdsp",
            "/vendor/lib/rfsa/adsp",
            "/system/lib/rfsa/adsp",
        ).filter { it.isNotEmpty() }.joinToString(";")
        try {
            Os.setenv("ADSP_LIBRARY_PATH", searchPath, true)
            OnlineRecognizer.prependAdspLibraryPath(internalCdsp.absolutePath)
            Log.i(TAG, "Configured ADSP_LIBRARY_PATH=$searchPath")
        } catch (e: Throwable) {
            Log.w(TAG, "ADSP_LIBRARY_PATH setup skipped: ${e.message}")
        }
        // Preload ORT and QNN runtime libraries into the app's linker namespace so Rust
        // dlopen("libonnxruntime.so") and QNN EP's dlopen("libQnnHtp.so") succeed even
        // when libraries are uncompressed inside base.apk (useLegacyPackaging = false).
        for (lib in listOf("onnxruntime", "QnnSystem", "QnnHtp")) {
            try {
                System.loadLibrary(lib)
                Log.i(TAG, "Preloaded native library: $lib")
            } catch (e: Throwable) {
                Log.w(TAG, "Optional native library $lib preload skipped: ${e.message}")
            }
        }
    }

    private fun ensureAssetExtracted(assetName: String) {
        val expectedLength = try {
            assets.openFd(assetName).use { it.length }
        } catch (_: Exception) {
            return
        }
        val target = File(filesDir, assetName)
        if (target.isFile && target.length() == expectedLength) {
            return
        }
        val tmp = File(filesDir, "$assetName.tmp")
        try {
            assets.open(assetName).use { input ->
                tmp.outputStream().buffered(256 * 1024).use { output ->
                    input.copyTo(output, 256 * 1024)
                }
            }
            if (target.exists()) target.delete()
            if (!tmp.renameTo(target)) {
                Log.w(TAG, "Failed to finalize extracted asset $assetName")
            } else {
                Log.i(TAG, "Extracted $assetName (${target.length()} bytes)")
            }
        } catch (e: Exception) {
            tmp.delete()
            Log.e(TAG, "Asset extraction failed for $assetName", e)
        }
    }
}
