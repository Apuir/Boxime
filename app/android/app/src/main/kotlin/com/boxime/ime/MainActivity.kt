package com.boxime.ime

import android.Manifest
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import androidx.core.app.ActivityCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.embedding.engine.FlutterEngineCache
import java.io.File

class MainActivity : FlutterActivity() {
    companion object {
        private const val REQ_SMS_PERMISSION = 4091
        private const val REQ_AUDIO_PERMISSION = 4092
        private const val REQ_IMPORT_SCHEME_FILE = 4093
        private const val REQ_IMPORT_SCHEME_FOLDER = 4094
        const val EXTRA_ACTION = "boxime_action"
        const val ACTION_REQUEST_AUDIO_PERMISSION = "request_audio_permission"
    }

    private val documents = LocalDocuments(this)
    private val packages by lazy { ModelPackages(File(filesDir, "model/managed")) }

    private fun modelOperation(result: MethodChannel.Result, operation: () -> Unit) {
        kotlin.concurrent.thread(name = "boxime-model-files") {
            val outcome = runCatching { operation() }
            runOnUiThread {
                outcome.fold({ result.success(true) }, {
                    result.error("MODEL", "操作失败，请检查模型完整性和可用空间", null)
                })
            }
        }
    }
    private val bindings = mutableListOf<AutoCloseable>()
    private var pendingSmsPermissionResult: MethodChannel.Result? = null
    private var pendingAudioPermissionResult: MethodChannel.Result? = null
    private var pendingSchemeImportResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleActionIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleActionIntent(intent)
    }

    private fun handleActionIntent(intent: Intent?) {
        if (intent?.getStringExtra(EXTRA_ACTION) == ACTION_REQUEST_AUDIO_PERMISSION) {
            if (!BoximeVoiceManager.hasAudioPermission(this)) {
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(Manifest.permission.RECORD_AUDIO),
                    REQ_AUDIO_PERMISSION
                )
            } else {
                BoximeVoiceManager.notifyPermissionChanged()
            }
        }
    }

    private fun nwpDiskStatus(): Map<String, Any?> {
        val ext = getExternalFilesDir(null)
        val current = packages.current()
        val dirs = listOfNotNull(
            current,
            ext?.let { File(it, "model/ctx") },
            File(filesDir, "model/ctx"),
            ext?.let { File(it, "model/nwp") },
            File(filesDir, "model/nwp"),
        )
        val modelDir = dirs.firstOrNull { File(it, "manifest.json").isFile }
        val lmFile = listOfNotNull(
            current?.let { File(it, "daily.bxlm") },
            ext?.let { File(it, "model/ctx/daily.bxlm") },
            ext?.let { File(it, "model/nwp/daily.bxlm") },
            ext?.let { File(it, "daily.bxlm") },
            File(filesDir, "model/ctx/daily.bxlm"),
            File(filesDir, "model/nwp/daily.bxlm"),
            File(filesDir, "daily.bxlm"),
            File(filesDir, "boxime.bxlm"),
        ).firstOrNull { it.isFile && it.length() > 0L }
        val modelBytes = modelDir?.listFiles()?.filter { it.isFile }?.sumOf { it.length() } ?: 0L
        return mapOf(
            "nwpInstalled" to (modelDir != null),
            "nwpDir" to (modelDir?.absolutePath ?: File(ext ?: filesDir, "model/ctx").absolutePath),
            "nwpBytes" to modelBytes,
            "lmInstalled" to (lmFile != null),
            "lmBytes" to (lmFile?.length() ?: 0L),
            "lmPath" to lmFile?.absolutePath,
        )
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        BoximeSettingsStore.init(filesDir)
        BoximeFeedbackController.init(this)
        BoximeClipboardStore.init(this)
        BoximePhraseStore.init(filesDir)
        BoximeSmsCodeManager.init(this)
        BoximeHandwritingManager.init(this)
        BoximeVoiceManager.init(this)
        BoximeSchemeManager.init(this)

        closeBindings()
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        bindings += BoximeSettingsStore.attachChannel(messenger, origin = "app")
        bindings += BoximeClipboardStore.attachChannel(messenger, origin = "app")
        bindings += BoximePhraseStore.attachChannel(messenger, origin = "app")
        bindings += BoximeSmsCodeManager.attachChannel(messenger)
        bindings += BoximeHandwritingManager.attachChannel(messenger)
        bindings += BoximeVoiceManager.attachChannel(messenger, this)
        bindings += BoximeSchemeManager.attachChannel(
            documents = documents,
            messenger = messenger,
            activityProvider = { this },
            onRequestPickFile = { res ->
                pendingSchemeImportResult?.success(mapOf("ok" to false, "cancelled" to true))
                pendingSchemeImportResult = res
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = "*/*"
                }
                @Suppress("DEPRECATION")
                startActivityForResult(intent, REQ_IMPORT_SCHEME_FILE)
            },
            onRequestPickFolder = { res ->
                pendingSchemeImportResult?.success(mapOf("ok" to false, "cancelled" to true))
                pendingSchemeImportResult = res
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                @Suppress("DEPRECATION")
                startActivityForResult(intent, REQ_IMPORT_SCHEME_FOLDER)
            },
        )

        MethodChannel(messenger, "com.boxime.ime/setup")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "writeBackup" -> documents.backup(call.arguments as String, result)
                    "readBackup" -> documents.backup(null, result)
                    "modelStatus" -> kotlin.concurrent.thread(name = "boxime-model-status") {
                        val state = runCatching { nwpDiskStatus() + packages.status() }
                        runOnUiThread {
                            state.fold(result::success) { result.error("MODEL", "读取模型目录失败", null) }
                        }
                    }
                    "importModel" -> documents.pick(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), result) {
                        packages.importTree(applicationContext, it)
                        true
                    }
                    "rollbackModel" -> modelOperation(result) { packages.rollback() }
                    "uninstallModel" -> modelOperation(result) { packages.uninstall() }
                    "personalWords", "resetLearning", "aiStatus", "applyModels" -> {
                        // Application prewarms this isolate even while the IME view is stopped.
                        val ime = FlutterEngineCache.getInstance().get(BoximeApplication.IME_ENGINE)
                        if (ime == null) result.error("UNAVAILABLE", "输入引擎未启动", null)
                        else MethodChannel(ime.dartExecutor.binaryMessenger, "com.boxime.ime/host")
                            .invokeMethod(call.method, call.arguments, result)
                    }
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
                        val nwp = nwpDiskStatus()
                        result.success(
                            mapOf(
                                "enabled" to enabled,
                                "selected" to selected,
                                "dynamicSeedArgb" to BoximeFeedbackController.resolveDynamicSeedArgb(this),
                                "smsPermissionGranted" to BoximeSmsCodeManager.hasSmsPermission(this),
                                "audioPermissionGranted" to BoximeVoiceManager.hasAudioPermission(this),
                            ) + nwp
                        )
                    }
                    "getSmsStatus" -> {
                        BoximeSmsCodeManager.syncReceiverRegistration()
                        result.success(mapOf(
                            "granted" to BoximeSmsCodeManager.hasSmsPermission(this),
                            "brand" to Build.BRAND,
                        ))
                    }
                    "openAppSettings" -> {
                        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.fromParts("package", packageName, null))
                        if (intent.resolveActivity(packageManager) != null) startActivity(intent)
                        else startActivity(Intent(Settings.ACTION_SETTINGS))
                        result.success(null)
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
                    "requestAudioPermission" -> {
                        if (BoximeVoiceManager.hasAudioPermission(this)) {
                            BoximeVoiceManager.notifyPermissionChanged()
                            result.success(true)
                        } else {
                            pendingAudioPermissionResult?.success(false)
                            pendingAudioPermissionResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.RECORD_AUDIO),
                                REQ_AUDIO_PERMISSION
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
        } else if (requestCode == REQ_AUDIO_PERMISSION) {
            BoximeVoiceManager.notifyPermissionChanged()
            val granted = BoximeVoiceManager.hasAudioPermission(this)
            pendingAudioPermissionResult?.success(granted)
            pendingAudioPermissionResult = null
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

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (BoximeVoiceManager.onActivityResult(requestCode, resultCode, data)) return
        if (requestCode == 4095) {
            documents.complete(if (resultCode == RESULT_OK) data?.data else null)
            return
        }
        if (requestCode == REQ_IMPORT_SCHEME_FILE || requestCode == REQ_IMPORT_SCHEME_FOLDER) {
            val pending = pendingSchemeImportResult
            pendingSchemeImportResult = null
            val uri = if (resultCode == RESULT_OK) data?.data else null
            if (uri == null) {
                pending?.success(mapOf("ok" to false, "cancelled" to true))
                return
            }
            if (requestCode == REQ_IMPORT_SCHEME_FILE) {
                BoximeSchemeManager.importDocumentUri(uri) { payload -> pending?.success(payload) }
            } else {
                BoximeSchemeManager.importTreeUri(uri) { payload -> pending?.success(payload) }
            }
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        documents.close()
        pendingSmsPermissionResult?.success(false)
        pendingSmsPermissionResult = null
        pendingAudioPermissionResult?.success(false)
        pendingAudioPermissionResult = null
        pendingSchemeImportResult?.success(mapOf("ok" to false, "cancelled" to true))
        pendingSchemeImportResult = null
        closeBindings()
        super.onDestroy()
    }
}
