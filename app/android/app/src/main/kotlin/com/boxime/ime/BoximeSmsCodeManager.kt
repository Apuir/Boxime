package com.boxime.ime

import android.Manifest
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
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
    private var currentCode: EphemeralSmsCode? = null

    private val expireRunnable = Runnable { clearCurrentCode() }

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
    }

    fun syncReceiverRegistration() {
        val ctx = appContext ?: return
        val shouldListen = enabled && hasSmsPermission(ctx)
        if (!shouldListen) clearCurrentCode()
        val receiver = ComponentName(ctx, BoximeSmsReceiver::class.java)
        val pm = ctx.packageManager
        try {
            val current = pm.getComponentEnabledSetting(receiver)
            // The manifest default is disabled. Only opt-in users receive cold starts.
            if ((current == PackageManager.COMPONENT_ENABLED_STATE_ENABLED) != shouldListen) {
                pm.setComponentEnabledSetting(
                    receiver,
                    if (shouldListen) PackageManager.COMPONENT_ENABLED_STATE_ENABLED
                    else PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                    PackageManager.DONT_KILL_APP,
                )
            }
        } catch (_: RuntimeException) {
            Log.w(TAG, "SMS receiver state unavailable")
        }
    }

    fun receive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION ||
            !enabled || !hasSmsPermission(context)) return
        try {
            val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent) ?: return
            val first = messages.firstOrNull() ?: return
            val remaining = VerificationCode.remainingMs(first.timestampMillis, System.currentTimeMillis())
            if (remaining == 0L) return
            val currentExpiry = currentCode?.expiresAtMs
            if (currentExpiry != null && first.timestampMillis > 0 &&
                first.timestampMillis + VerificationCode.TTL_MS < currentExpiry) return
            val body = messages.joinToString("") { it.messageBody ?: it.displayMessageBody.orEmpty() }
            val (code, source) = VerificationCode.extract(body, first.displayOriginatingAddress.orEmpty()) ?: return
            publishCode(code, source, remaining)
        } catch (_: RuntimeException) {
            // Never log PDUs, senders or message bodies.
            return
        }
    }

    private fun publishCode(code: String, source: String, ttl: Long = VerificationCode.TTL_MS) {
        val now = System.currentTimeMillis()
        val entry = EphemeralSmsCode(
            code = code,
            source = source.ifBlank { "短信" },
            receivedAtMs = now,
            expiresAtMs = now + ttl,
        )
        currentCode = entry
        mainHandler.removeCallbacks(expireRunnable)
        mainHandler.postDelayed(expireRunnable, ttl)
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
                    if (currentCode?.expiresAtMs == call.argument<Number>("expires_at_ms")?.toLong()) {
                        clearCurrentCode()
                    }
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

class BoximeSmsReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        BoximeSmsCodeManager.receive(context, intent)
    }
}
