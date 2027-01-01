package com.boxime.ime

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors

// Android may reject a clipboard write. Do not log exceptions containing payloads
// or read the clipboard back, which could already belong to a different app.
internal inline fun writeClipboard(write: () -> Unit): Boolean = try {
    write()
    true
} catch (_: Exception) {
    false
}

data class ClipboardRecord(
    val id: String,
    val text: String,
    val createdAtMs: Long,
    val pinned: Boolean = false,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("id", id)
        put("text", text)
        put("created_at_ms", createdAtMs)
        put("pinned", pinned)
    }

    fun toMap(): Map<String, Any> = mapOf(
        "id" to id,
        "text" to text,
        "created_at_ms" to createdAtMs,
        "pinned" to pinned,
    )

    companion object {
        fun fromJson(obj: JSONObject): ClipboardRecord? {
            val id = obj.optString("id", "").takeIf { it.isNotEmpty() } ?: return null
            val text = obj.optString("text", "")
            if (text.isBlank()) return null
            val ts = obj.optLong("created_at_ms", System.currentTimeMillis())
            val pinned = obj.optBoolean("pinned", false)
            return ClipboardRecord(id = id, text = text, createdAtMs = ts, pinned = pinned)
        }
    }
}

/**
 * Process-wide clipboard monitor and persisted history store shared across
 * MainActivity and BoximeInputMethodService isolates.
 *
 * Strictly ignores password / sensitive clipboard entries and performs all disk
 * writes off the main thread.
 */
object BoximeClipboardStore {
    const val CHANNEL_NAME = "com.boxime.ime/clipboard"
    private const val TAG = "BoximeClipboard"
    private const val FILE_NAME = "boxime_clipboard.json"
    private val policy = ClipboardPolicy()

    interface Listener {
        val origin: String
        fun onClipboardChanged(items: List<Map<String, Any>>)
        fun onQuickPasteChanged(clip: Map<String, Any>?)
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "boxime-clipboard-io").apply { isDaemon = true }
    }
    private val listeners = CopyOnWriteArrayList<Listener>()
    private val items = ArrayList<ClipboardRecord>()

    @Volatile
    private var initialized = false

    @Volatile
    private var storeFile: File? = null

    @Volatile
    private var clipboardManager: ClipboardManager? = null

    @Volatile
    private var enabled = true

    @Volatile
    private var extractCopiedCodes = false

    @Volatile
    private var maxItems = 50

    @Volatile
    private var retentionDays = 7

    // Tracks the latest system primary clip already imported or explicitly deleted by the user,
    // so reopening the clipboard panel never resurrects deleted entries or bumps old timestamps.
    @Volatile
    private var lastSystemClipText: String? = null

    @Volatile
    private var lastSystemClipTs: Long = 0L

    @Volatile
    private var lastDeletedSystemText: String? = null

    @Volatile
    private var lastDeleteWallMs: Long = 0L

    private val systemClipListener = ClipboardManager.OnPrimaryClipChangedListener {
        captureCurrentPrimaryClip(fromListener = true)
    }

    private val settingsSyncListener = object : BoximeSettingsStore.Listener {
        override val origin: String = "clipboard_native"
        override fun onSettingsChanged(json: String?, revision: Long) {
            applyClipboardSettings(json)
        }
    }

    @Synchronized
    fun init(context: Context) {
        if (initialized) return
        val appCtx = context.applicationContext
        storeFile = File(appCtx.filesDir, FILE_NAME)
        privacyState = appCtx.getSharedPreferences("clipboard_privacy", Context.MODE_PRIVATE)
        privateSession = privacyState.getBoolean("blocked", false)
        ignoreThrough = privacyState.getLong("cutoff", 0L)
        applyClipboardSettings(BoximeSettingsStore.currentJson())
        BoximeSettingsStore.addListener(settingsSyncListener)
        loadFromDisk()
        pruneLocked()

        val cm = appCtx.getSystemService(ClipboardManager::class.java)
        clipboardManager = cm
        try {
            cm?.addPrimaryClipChangedListener(systemClipListener)
        } catch (e: Exception) {
            Log.w(TAG, "Unable to register system clipboard listener", e)
        }
        initialized = true
    }

    private lateinit var privacyState: android.content.SharedPreferences
    private var privateSession = false
    private var ignoreThrough = 0L

    @Synchronized
    fun setSessionPrivate(value: Boolean) {
        if (privateSession == value) return
        if (!value) ignoreThrough = System.currentTimeMillis()
        // Keep only a cutoff, never a copy or digest of a private clipboard item.
        privacyState.edit().putBoolean("blocked", value).putLong("cutoff", ignoreThrough).apply()
        privateSession = value
        if (value) pushQuickPaste(null)
    }

    private fun applyClipboardSettings(json: String?) {
        var nextEnabled = true
        var nextCodes = false
        var nextMax = 50
        var nextDays = 7
        if (!json.isNullOrBlank()) {
            try {
                val settings = JSONObject(json)
                if (settings.optBoolean("incognito")) setSessionPrivate(true)
                nextCodes = settings.optJSONObject("sms_code")?.optBoolean("enabled", false) == true
                val clipObj = settings.optJSONObject("clipboard")
                if (clipObj != null) {
                    nextEnabled = clipObj.optBoolean("enabled", true)
                    nextMax = clipObj.optInt("max_items", 50).coerceIn(10, 200)
                    nextDays = clipObj.optInt("retention_days", 7).coerceIn(1, 90)
                }
            } catch (_: Exception) {
                // Keep defaults on malformed payload.
            }
        }
        if ((enabled && !nextEnabled) || extractCopiedCodes != nextCodes) pushQuickPaste(null)
        enabled = nextEnabled
        extractCopiedCodes = nextCodes
        maxItems = nextMax
        retentionDays = nextDays
        synchronized(this) {
            if (pruneLocked()) {
                persistAsync(items.toList())
                broadcast(snapshotMapsLocked(), senderOrigin = "settings")
            }
        }
    }

    private fun readPrimaryClip(): Pair<String, Long>? {
        val cm = clipboardManager ?: return null
        val clip = try {
            cm.primaryClip
        } catch (_: SecurityException) {
            return null
        } catch (e: Exception) {
            Log.w(TAG, "Failed to read primary clip", e)
            return null
        } ?: return null

        if (isSensitiveClip(clip.description)) return null
        if (clip.itemCount <= 0) return null
        val rawText = clip.getItemAt(0)?.text?.toString() ?: return null
        if (rawText.isBlank()) return null
        return rawText to clip.description.timestamp
    }

    private fun tryClearSystemPrimaryClip(expectedText: String) {
        pushQuickPaste(null)
        lastDeletedSystemText = expectedText
        lastDeleteWallMs = System.currentTimeMillis()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            try {
                clipboardManager?.clearPrimaryClip()
            } catch (_: Exception) {
                // Best-effort; persisted lastSystemClipText still guarantees non-resurrection.
            }
        }
    }

    @Synchronized
    private fun captureCurrentPrimaryClip(fromListener: Boolean) {
        if (!enabled || privateSession) return
        val (text, clipTs) = readPrimaryClip() ?: return pushQuickPaste(null)
        val now = System.currentTimeMillis()
        if (clipTs in 1..ignoreThrough || (clipTs == 0L && !fromListener && ignoreThrough > 0)) return
        if (text == lastDeletedSystemText && (clipTs == 0L || clipTs == lastSystemClipTs) &&
            (!fromListener || now - lastDeleteWallMs < 1500L)) return pushQuickPaste(null)
        val alreadyHandled = text == lastSystemClipText && clipTs == lastSystemClipTs &&
            (clipTs > 0 || !fromListener)
        if (alreadyHandled && items.none { it.text == text }) {
            return pushQuickPaste(null)
        }

        // History is sorted by pin status. Only the actual primary clip may appear
        // as a shortcut, even if a different entry heads the history.
        val decision = policy.inspect(text, clipTs, fromListener, extractCopiedCodes, now)
        pushQuickPaste(decision.shortcut)
        // Keep OTPs out of both history and its persisted de-duplication marker.
        if (!decision.saveToHistory || alreadyHandled) return
        lastSystemClipText = text
        lastSystemClipTs = clipTs
        addEntryLocked(text, origin = "system")
    }

    private fun pushQuickPaste(clip: Map<String, Any>?) {
        for (listener in listeners) {
            if (listener.origin == "ime") listener.onQuickPasteChanged(clip)
        }
    }

    private fun isSensitiveClip(desc: ClipDescription?): Boolean {
        val extras = desc?.extras ?: return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            extras.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false)
        ) {
            return true
        }
        if (extras.getBoolean("android.content.extra.IS_SENSITIVE", false)) {
            return true
        }
        if (extras.getBoolean("com.lge.clipboard.IS_SENSITIVE", false)) {
            return true
        }
        return false
    }

    private fun addEntryLocked(text: String, origin: String) {
        val now = System.currentTimeMillis()
        val existingIdx = items.indexOfFirst { it.text == text }
        val pinned = if (existingIdx >= 0) items[existingIdx].pinned else false
        val id = if (existingIdx >= 0) items[existingIdx].id else UUID.randomUUID().toString()
        if (existingIdx >= 0) {
            items.removeAt(existingIdx)
        }
        items.add(0, ClipboardRecord(id = id, text = text, createdAtMs = now, pinned = pinned))
        sortAndPruneLocked()
        val snapshot = items.toList()
        val maps = snapshotMapsLocked()
        persistAsync(snapshot)
        broadcast(maps, senderOrigin = origin)
    }

    @Synchronized
    fun findItem(id: String): ClipboardRecord? = items.firstOrNull { it.id == id }

    @Synchronized
    fun edit(id: String, previous: String, text: String, origin: String): List<Map<String, Any>>? {
        if (text.isBlank() || text.length > ClipboardPolicy.MAX_ITEM_CHARS) return null
        val old = findItem(id)?.takeIf { it.text == previous } ?: return null
        if (text == old.text) return snapshotMapsLocked()
        val duplicate = items.firstOrNull { it.text == text }
        val isPrimary = enabled && readPrimaryClip()?.first == old.text
        if (isPrimary && !copyToSystem(text)) return null
        items.removeAll { it.id == id || it.text == text }
        items.add(old.copy(text = text, pinned = old.pinned || duplicate?.pinned == true,
            createdAtMs = System.currentTimeMillis()))
        sortAndPruneLocked()
        if (isPrimary) {
            val updated = readPrimaryClip()
            if (updated?.first == text) {
                lastSystemClipText = text
                lastSystemClipTs = updated.second
                pushQuickPaste(policy.inspect(
                    text, updated.second, true, extractCopiedCodes, System.currentTimeMillis(),
                ).shortcut)
            } else {
                pushQuickPaste(null)
            }
        }
        val maps = snapshotMapsLocked()
        persistAsync(items.toList())
        broadcast(maps, senderOrigin = origin)
        return maps
    }

    @Synchronized
    fun togglePin(id: String, origin: String): List<Map<String, Any>> {
        val idx = items.indexOfFirst { it.id == id }
        if (idx >= 0) {
            val cur = items[idx]
            items[idx] = cur.copy(pinned = !cur.pinned)
            sortAndPruneLocked()
            val snapshot = items.toList()
            val maps = snapshotMapsLocked()
            persistAsync(snapshot)
            broadcast(maps, senderOrigin = origin)
            return maps
        }
        return snapshotMapsLocked()
    }

    @Synchronized
    fun delete(id: String, origin: String): List<Map<String, Any>> {
        val target = items.firstOrNull { it.id == id }
        val currentSystem = readPrimaryClip()
        if (target != null && currentSystem?.first == target.text) {
            tryClearSystemPrimaryClip(target.text)
        }
        val removed = items.removeAll { it.id == id }
        val maps = snapshotMapsLocked()
        if (removed) {
            persistAsync(items.toList())
            broadcast(maps, senderOrigin = origin)
        }
        return maps
    }

    @Synchronized
    fun clear(includePinned: Boolean, origin: String): List<Map<String, Any>> {
        val currentSystem = readPrimaryClip()
        val willRemoveTexts = if (includePinned) {
            items.map { it.text }.toSet()
        } else {
            items.filter { !it.pinned }.map { it.text }.toSet()
        }
        if (currentSystem != null && currentSystem.first in willRemoveTexts) {
            tryClearSystemPrimaryClip(currentSystem.first)
        }
        val removed = if (includePinned) {
            val had = items.isNotEmpty()
            items.clear()
            had
        } else {
            items.removeAll { !it.pinned }
        }
        val maps = snapshotMapsLocked()
        if (removed) {
            persistAsync(items.toList())
            broadcast(maps, senderOrigin = origin)
        }
        return maps
    }

    @Synchronized
    fun copyToSystem(text: String): Boolean {
        val manager = clipboardManager ?: return false
        return writeClipboard { manager.setPrimaryClip(ClipData.newPlainText("Boxime", text)) }
    }

    @Synchronized
    fun currentItems(): List<Map<String, Any>> {
        if (pruneLocked()) {
            persistAsync(items.toList())
        }
        return snapshotMapsLocked()
    }

    fun attachChannel(messenger: BinaryMessenger, origin: String): AutoCloseable {
        val channel = MethodChannel(messenger, CHANNEL_NAME)
        val listener = object : Listener {
            override val origin: String = origin
            override fun onClipboardChanged(items: List<Map<String, Any>>) {
                channel.invokeMethod("onClipboardChanged", items)
            }
            override fun onQuickPasteChanged(clip: Map<String, Any>?) {
                channel.invokeMethod("onQuickPasteChanged", clip)
            }
        }
        listeners.addIfAbsent(listener)
        channel.setMethodCallHandler { call: MethodCall, result: MethodChannel.Result ->
            when (call.method) {
                "listItems" -> {
                    // Opportunistically capture a genuinely new primary clip (never resurrecting
                    // clips that were already imported or explicitly deleted by the user).
                    captureCurrentPrimaryClip(fromListener = false)
                    result.success(currentItems())
                }
                "refreshQuickPaste" -> {
                    captureCurrentPrimaryClip(fromListener = false)
                    result.success(null)
                }
                "editItem" -> {
                    val updated = edit(
                        call.argument<String>("id").orEmpty(),
                        call.argument<String>("previous").orEmpty(),
                        call.argument<String>("text").orEmpty(),
                        origin,
                    )
                    if (updated == null) result.error("EDIT_FAILED", "记录已变更或内容无效", null)
                    else result.success(updated)
                }
                "togglePin" -> {
                    val id = call.argument<String>("id")
                    if (id == null) {
                        result.error("INVALID_ARGS", "Missing id", null)
                    } else {
                        result.success(togglePin(id, origin))
                    }
                }
                "deleteItem" -> {
                    val id = call.argument<String>("id")
                    if (id == null) {
                        result.error("INVALID_ARGS", "Missing id", null)
                    } else {
                        result.success(delete(id, origin))
                    }
                }
                "clearItems" -> {
                    val includePinned = call.argument<Boolean>("includePinned") ?: false
                    result.success(clear(includePinned, origin))
                }
                "copyText" -> {
                    val text = call.argument<String>("text")
                    result.success(!text.isNullOrBlank() && copyToSystem(text))
                }
                else -> result.notImplemented()
            }
        }
        return AutoCloseable {
            listeners.remove(listener)
            channel.setMethodCallHandler(null)
        }
    }

    private fun sortAndPruneLocked() {
        items.sortWith(
            compareByDescending<ClipboardRecord> { it.pinned }
                .thenByDescending { it.createdAtMs }
        )
        pruneLocked()
    }

    private fun pruneLocked(): Boolean {
        val before = items.size
        val cutoff = System.currentTimeMillis() - retentionDays * 86_400_000L
        items.removeAll { !it.pinned && it.createdAtMs < cutoff }
        var unpinnedSeen = 0
        val iter = items.iterator()
        while (iter.hasNext()) {
            val item = iter.next()
            if (!item.pinned) {
                unpinnedSeen += 1
                if (unpinnedSeen > maxItems) {
                    iter.remove()
                }
            }
        }
        return items.size != before
    }

    private fun snapshotMapsLocked(): List<Map<String, Any>> = items.map { it.toMap() }

    private fun broadcast(maps: List<Map<String, Any>>, senderOrigin: String) {
        val snapshot = listeners.toList()
        val task = Runnable {
            for (listener in snapshot) {
                if (listener.origin == senderOrigin) continue
                try {
                    listener.onClipboardChanged(maps)
                } catch (e: Exception) {
                    Log.w(TAG, "Failed to push clipboard update to ${listener.origin}", e)
                }
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            task.run()
        } else {
            mainHandler.post(task)
        }
    }

    private fun loadFromDisk() {
        val file = storeFile ?: return
        if (!file.isFile) return
        try {
            val raw = file.readText(Charsets.UTF_8).trim()
            if (raw.isEmpty()) return
            items.clear()
            val arr: JSONArray = if (raw.startsWith("{")) {
                val root = JSONObject(raw)
                lastSystemClipText = if (root.isNull("last_system_text")) {
                    null
                } else {
                    root.optString("last_system_text", "").takeIf { it.isNotEmpty() }
                }
                lastSystemClipTs = root.optLong("last_system_ts", 0L)
                root.optJSONArray("items") ?: JSONArray()
            } else {
                JSONArray(raw)
            }
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                val record = ClipboardRecord.fromJson(obj) ?: continue
                items.add(record)
            }
            sortAndPruneLocked()
        } catch (e: Exception) {
            Log.w(TAG, "Ignoring unreadable clipboard store", e)
            items.clear()
        }
    }

    private fun persistAsync(snapshot: List<ClipboardRecord>) {
        val target = storeFile ?: return
        val handledText = lastSystemClipText
        val handledTs = lastSystemClipTs
        ioExecutor.execute {
            val tmp = File(target.parentFile, "$FILE_NAME.tmp")
            try {
                val arr = JSONArray()
                for (entry in snapshot) arr.put(entry.toJson())
                val root = JSONObject().apply {
                    if (handledText != null) {
                        put("last_system_text", handledText)
                    } else {
                        put("last_system_text", JSONObject.NULL)
                    }
                    put("last_system_ts", handledTs)
                    put("items", arr)
                }
                val payload = root.toString()
                target.parentFile?.mkdirs()
                tmp.writeText(payload, Charsets.UTF_8)
                if (target.exists() && !target.delete()) {
                    Log.w(TAG, "Could not remove old clipboard file")
                }
                if (!tmp.renameTo(target)) {
                    target.writeText(payload, Charsets.UTF_8)
                    tmp.delete()
                }
            } catch (e: Exception) {
                tmp.delete()
                Log.e(TAG, "Failed to persist clipboard history", e)
            }
        }
    }
}
