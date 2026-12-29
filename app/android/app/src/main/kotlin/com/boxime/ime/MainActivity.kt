package com.boxime.ime

import android.content.Intent
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var settingsBinding: AutoCloseable? = null
    private var clipboardBinding: AutoCloseable? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        BoximeSettingsStore.init(filesDir)
        BoximeClipboardStore.init(this)
        settingsBinding?.close()
        clipboardBinding?.close()
        settingsBinding = BoximeSettingsStore.attachChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            origin = "app"
        )
        clipboardBinding = BoximeClipboardStore.attachChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            origin = "app"
        )
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.boxime.ime/setup")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openImeSettings" -> {
                        startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS))
                        result.success(null)
                    }
                    "showImePicker" -> {
                        getSystemService(InputMethodManager::class.java).showInputMethodPicker()
                        result.success(null)
                    }
                    "getImeStatus" -> {
                        val imm = getSystemService(InputMethodManager::class.java)
                        val enabled = imm?.enabledInputMethodList?.any {
                            it.packageName == packageName
                        } == true
                        val currentDefault = try {
                            Settings.Secure.getString(
                                contentResolver,
                                Settings.Secure.DEFAULT_INPUT_METHOD
                            ) ?: ""
                        } catch (_: Exception) {
                            ""
                        }
                        val selected = currentDefault.startsWith("$packageName/")
                        result.success(
                            mapOf(
                                "enabled" to enabled,
                                "selected" to selected,
                            )
                        )
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        settingsBinding?.close()
        clipboardBinding?.close()
        settingsBinding = null
        clipboardBinding = null
        super.onDestroy()
    }
}
