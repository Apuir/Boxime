package com.boxime.ime

import android.app.Application
import android.util.Log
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

    private var imeSettingsBinding: AutoCloseable? = null
    private var imeClipboardBinding: AutoCloseable? = null

    override fun onCreate() {
        super.onCreate()
        BoximeSettingsStore.init(filesDir)
        BoximeClipboardStore.init(this)
        ensureAssetExtracted("wanxiang.bxlex")
        ensureAssetExtracted("boxime.bxlm")

        val engine = FlutterEngine(this)
        // Bind settings and clipboard channels before running imeMain so updates from
        // MainActivity hot-sync even before the IME service creates its input view.
        imeSettingsBinding = BoximeSettingsStore.attachChannel(
            engine.dartExecutor.binaryMessenger,
            origin = "ime"
        )
        imeClipboardBinding = BoximeClipboardStore.attachChannel(
            engine.dartExecutor.binaryMessenger,
            origin = "ime"
        )
        val bundle = FlutterInjector.instance().flutterLoader().findAppBundlePath()
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(bundle, "imeMain"),
            listOf(filesDir.absolutePath)
        )
        FlutterEngineCache.getInstance().put(IME_ENGINE, engine)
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
