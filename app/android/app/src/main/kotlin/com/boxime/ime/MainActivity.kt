package com.boxime.ime

import android.Manifest
import android.content.Intent
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import androidx.core.app.ActivityCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val REQ_SMS_PERMISSION = 4091
    }

    private val bindings = mutableListOf<AutoCloseable>()
    private var pendingSmsPermissionResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        BoximeSettingsStore.init(filesDir)
        BoximeFeedbackController.init(this)
        BoximeClipboardStore.init(this)
        BoximePhraseStore.init(filesDir)
        BoximeSmsCodeManager.init(this)

        closeBindings()
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        bindings += BoximeSettingsStore.attachChannel(messenger, origin = "app")
        bindings += BoximeClipboardStore.attachChannel(messenger, origin = "app")
        bindings += BoximePhraseStore.attachChannel(messenger, origin = "app")
        bindings += BoximeSmsCodeManager.attachChannel(messenger)

        MethodChannel(messenger, "com.boxime.ime/setup")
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
                                "dynamicSeedArgb" to BoximeFeedbackController.resolveDynamicSeedArgb(this),
                                "smsPermissionGranted" to BoximeSmsCodeManager.hasSmsPermission(this),
                            )
                        )
                    }
                    "requestSmsPermission" -> {
                        if (BoximeSmsCodeManager.hasSmsPermission(this)) {
                            BoximeSmsCodeManager.syncReceiverRegistration()
                            result.success(true)
                        } else {
                            pendingSmsPermissionResult?.success(false)
                            pendingSmsPermissionResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.RECEIVE_SMS),
                                REQ_SMS_PERMISSION
                            )
                        }
                    }
                    "testFeedback" -> {
                        BoximeFeedbackController.performKeyFeedback(window?.decorView)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_SMS_PERMISSION) {
            BoximeSmsCodeManager.syncReceiverRegistration()
            val granted = BoximeSmsCodeManager.hasSmsPermission(this)
            pendingSmsPermissionResult?.success(granted)
            pendingSmsPermissionResult = null
        }
    }

    private fun closeBindings() {
        for (b in bindings) {
            try {
                b.close()
            } catch (_: Exception) {
            }
        }
        bindings.clear()
    }

    override fun onDestroy() {
        pendingSmsPermissionResult?.success(false)
        pendingSmsPermissionResult = null
        closeBindings()
        super.onDestroy()
    }
}
