package com.boxime.ime

import android.content.Intent
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var settingsBinding: AutoCloseable? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        BoximeSettingsStore.init(filesDir)
        settingsBinding?.close()
        settingsBinding = BoximeSettingsStore.attachChannel(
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
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        settingsBinding?.close()
        settingsBinding = null
        super.onDestroy()
    }
}
