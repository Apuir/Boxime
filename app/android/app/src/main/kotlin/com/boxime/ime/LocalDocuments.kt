package com.boxime.ime

import android.app.Activity
import android.content.Intent
import android.net.Uri
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import kotlin.concurrent.thread

/** One system picker per operation. Keep the URI grant local to this activity. */
internal class LocalDocuments(private val activity: Activity) {
    private var pending: MethodChannel.Result? = null
    private var transfer: ((Uri) -> Any)? = null

    fun pick(intent: Intent, result: MethodChannel.Result, block: (Uri) -> Any) {
        if (pending != null) return result.error("BUSY", "已有文件操作", null)
        pending = result
        transfer = block
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, 4095)
        } catch (_: Exception) {
            close()
        }
    }

    fun backup(text: String?, result: MethodChannel.Result) {
        val intent = if (text == null) Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*")
            else Intent(Intent.ACTION_CREATE_DOCUMENT).setType("application/json")
                .putExtra(Intent.EXTRA_TITLE, "Boxime-backup.json")
        pick(intent.addCategory(Intent.CATEGORY_OPENABLE), result) { uri ->
            val resolver = activity.contentResolver
            val limit = 16 * 1024 * 1024
            if (text == null) {
                val bytes = ByteArrayOutputStream()
                checkNotNull(resolver.openInputStream(uri)).use { stream ->
                    val buffer = ByteArray(65536)
                    while (true) {
                        val n = stream.read(buffer)
                        if (n < 0) break
                        require(bytes.size() + n <= limit)
                        bytes.write(buffer, 0, n)
                    }
                }
                bytes.toByteArray().decodeToString(throwOnInvalidSequence = true)
            } else {
                val bytes = text.toByteArray()
                require(bytes.size <= limit)
                checkNotNull(resolver.openOutputStream(uri, "wt")).use { it.write(bytes) }
                true
            }
        }
    }

    fun complete(uri: Uri?) {
        val result = pending ?: return
        val block = transfer ?: return
        pending = null
        transfer = null
        if (uri == null) return result.success(null)
        thread(name = "boxime-document") {
            val value = runCatching { block(uri) }
            activity.runOnUiThread {
                value.fold({ result.success(it) }, { result.error("IO", "文件操作失败，请检查格式、权限或可用空间", null) })
            }
        }
    }

    fun close() {
        pending?.error("CLOSED", "文件选择未完成", null)
        pending = null
        transfer = null
    }
}
