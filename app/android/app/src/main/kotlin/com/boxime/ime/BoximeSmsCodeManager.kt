package com.boxime.ime

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Telephony
import android.util.Log
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.concurrent.CopyOnWriteArrayList

data class EphemeralSmsCode(
    val code: String,
    val source: String,
    val receivedAtMs: Long,
    val expiresAtMs: Long,
) {
    fun toMap(): Map<String, Any> = mapOf(
        "code" to code,
        "source" to source,
        "received_at_ms" to receivedAtMs,
        "expires_at_ms" to expiresAtMs,
    )
}

/**
 * Ephemeral SMS verification code detector.
 *
 * Security invariant: extracted codes live strictly in volatile memory with a short
 * TTL and are NEVER written to persistent clipboard history.
 */
object BoximeSmsCodeManager {
    const val CHANNEL_NAME = "com.boxime.ime/sms_code"
    private const val TAG = "BoximeSmsCode"
    private const val TTL_MS = 180_000L

    private val keywordRegex = Regex(
        "(验证码|校验码|动态码|确认码|安全码|口令|verification|verify|otp|passcode|security\\s*code|one[- ]time)",
        RegexOption.IGNORE_CASE
    )
    private val sourceRegex = Regex("【([^】]{1,16})】")
    private val codeNearKeywordRegex = Regex(
        "(?:验证码|校验码|动态码|确认码|安全码|code|otp|passcode)[^0-9A-Za-z]{0,10}([0-9]{4,8})",
        RegexOption.IGNORE_CASE
    )
    private val fallbackDigitsRegex = Regex("(?<![0-9A-Za-z])([0-9]{4,8})(?![0-9A-Za-z])")

    interface Listener {
        fun onSmsCodeChanged(code: Map<String, Any>?)
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val listeners = CopyOnWriteArrayList<Listener>()

    @Volatile
    private var appContext: Context? = null

    @Volatile
    private var enabled = false

    @Volatile
    private var receiverRegistered = false

    @Volatile
    private var currentCode: EphemeralSmsCode? = null

    private val expireRunnable = Runnable { clearCurrentCode() }

    private val smsReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (!enabled || intent?.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
            val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent) ?: return
            if (messages.isEmpty()) return
            val fullBody = messages.joinToString("") { it.messageBody ?: "" }
            val sender = messages.firstOrNull()?.displayOriginatingAddress ?: ""
            val extracted = extractCode(fullBody, sender) ?: return
            publishCode(extracted.first, extracted.second)
        }
    }

    private val settingsListener = object : BoximeSettingsStore.Listener {
        override val origin: String = "sms_native"
        override fun onSettingsChanged(json: String?, revision: Long) {
            applySettings(json)
        }
    }

    fun init(context: Context) {
        appContext = context.applicationContext
        applySettings(BoximeSettingsStore.currentJson())
        BoximeSettingsStore.addListener(settingsListener)
    }

    fun hasSmsPermission(context: Context): Boolean {
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.RECEIVE_SMS
        ) == PackageManager.PERMISSION_GRANTED
    }

    fun applySettings(json: String?) {
        var nextEnabled = false
        if (!json.isNullOrBlank()) {
            try {
                nextEnabled = JSONObject(json).optJSONObject("sms_code")?.optBoolean("enabled", false)
                    ?: false
            } catch (_: Exception) {
            }
        }
        enabled = nextEnabled
        syncReceiverRegistration()
        if (!enabled) {
            clearCurrentCode()
        }
    }

    fun syncReceiverRegistration() {
        val ctx = appContext ?: return
        val shouldListen = enabled && hasSmsPermission(ctx)
        if (shouldListen && !receiverRegistered) {
            try {
                val filter = IntentFilter(Telephony.Sms.Intents.SMS_RECEIVED_ACTION)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    ctx.registerReceiver(smsReceiver, filter, Context.RECEIVER_EXPORTED)
                } else {
                    @Suppress("UnspecifiedRegisterReceiverFlag")
                    ctx.registerReceiver(smsReceiver, filter)
                }
                receiverRegistered = true
            } catch (e: Exception) {
                Log.w(TAG, "Failed to register SMS receiver", e)
            }
        } else if (!shouldListen && receiverRegistered) {
            try {
                ctx.unregisterReceiver(smsReceiver)
            } catch (_: Exception) {
            }
            receiverRegistered = false
        }
    }

    fun extractCode(body: String, fallbackSender: String = ""): Pair<String, String>? {
        if (!keywordRegex.containsMatchIn(body)) return null
        val code = codeNearKeywordRegex.find(body)?.groupValues?.getOrNull(1)
            ?: fallbackDigitsRegex.find(body)?.groupValues?.getOrNull(1)
            ?: return null
        val source = sourceRegex.find(body)?.groupValues?.getOrNull(1)?.trim()
            ?: fallbackSender.take(12).ifBlank { "短信" }
        return code to source
    }

    fun publishCode(code: String, source: String) {
        val now = System.currentTimeMillis()
        val entry = EphemeralSmsCode(
            code = code,
            source = source.ifBlank { "短信" },
            receivedAtMs = now,
            expiresAtMs = now + TTL_MS,
        )
        currentCode = entry
        mainHandler.removeCallbacks(expireRunnable)
        mainHandler.postDelayed(expireRunnable, TTL_MS)
        broadcast(entry.toMap())
    }

    fun clearCurrentCode() {
        mainHandler.removeCallbacks(expireRunnable)
        if (currentCode != null) {
            currentCode = null
            broadcast(null)
        }
    }

    fun activeCodeMap(): Map<String, Any>? {
        val cur = currentCode ?: return null
        if (System.currentTimeMillis() >= cur.expiresAtMs) {
            clearCurrentCode()
            return null
        }
        return cur.toMap()
    }

    fun attachChannel(messenger: BinaryMessenger): AutoCloseable {
        val channel = MethodChannel(messenger, CHANNEL_NAME)
        val listener = object : Listener {
            override fun onSmsCodeChanged(code: Map<String, Any>?) {
                channel.invokeMethod("onSmsCodeChanged", code)
            }
        }
        listeners.addIfAbsent(listener)
        channel.setMethodCallHandler { call: MethodCall, result: MethodChannel.Result ->
            when (call.method) {
                "getActiveCode" -> result.success(activeCodeMap())
                "consumeCode" -> {
                    clearCurrentCode()
                    result.success(null)
                }
                "simulateCode" -> {
                    val code = call.argument<String>("code") ?: "628491"
                    val source = call.argument<String>("source") ?: "模拟测试"
                    publishCode(code, source)
                    result.success(activeCodeMap())
                }
                else -> result.notImplemented()
            }
        }
        return AutoCloseable {
            listeners.remove(listener)
            channel.setMethodCallHandler(null)
        }
    }

    private fun broadcast(payload: Map<String, Any>?) {
        val snapshot = listeners.toList()
        val task = Runnable {
            for (l in snapshot) {
                try {
                    l.onSmsCodeChanged(payload)
                } catch (_: Exception) {
                }
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) task.run() else mainHandler.post(task)
    }
}
