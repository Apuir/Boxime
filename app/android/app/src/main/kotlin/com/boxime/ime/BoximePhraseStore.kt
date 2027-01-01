package com.boxime.ime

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

data class PhraseRecord(
    val id: String,
    val label: String,
    val text: String,
    val createdAtMs: Long,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("id", id)
        put("label", label)
        put("text", text)
        put("created_at_ms", createdAtMs)
    }

    fun toMap(): Map<String, Any> = mapOf(
        "id" to id,
        "label" to label,
        "text" to text,
        "created_at_ms" to createdAtMs,
    )

    companion object {
        fun fromJson(obj: JSONObject): PhraseRecord? {
            val id = obj.optString("id", "").takeIf { it.isNotEmpty() } ?: return null
            val text = obj.optString("text", "")
            if (text.isBlank()) return null
            val label = obj.optString("label", "")
            val ts = obj.optLong("created_at_ms", System.currentTimeMillis())
            return PhraseRecord(id = id, label = label, text = text, createdAtMs = ts)
        }
    }
}

/**
 * Persisted user quick-phrase store shared across MainActivity and IME isolates.
 */
object BoximePhraseStore {
    const val CHANNEL_NAME = "com.boxime.ime/phrases"
    private const val TAG = "BoximePhrases"

    interface Listener {
        val origin: String
        fun onPhrasesChanged(items: List<Map<String, Any>>)
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    @Volatile
    internal var revision = 0L
        private set
    private val listeners = CopyOnWriteArrayList<Listener>()
    private val items = ArrayList<PhraseRecord>()

    @Volatile
    private var initialized = false

    @Volatile
    private lateinit var files: BackupFiles

    @Synchronized
    fun init(filesDir: File) {
        if (initialized) return
        files = BackupFiles(filesDir)
        val file = files.original(BackupFiles.PHRASES)
        if (file?.isFile == true) {
            loadFromDisk(file)
        } else {
            val now = System.currentTimeMillis()
            items.add(PhraseRecord("seed_1", "回复", "好的，收到！", now))
            items.add(PhraseRecord("seed_2", "稍等", "稍等一下，我马上回复你。", now - 1000))
            persistAsync(items.toList())
        }
        initialized = true
    }

    @Synchronized
    fun listMaps(): List<Map<String, Any>> = items.map { it.toMap() }

    @Synchronized
    fun upsert(id: String?, label: String, text: String, origin: String): List<Map<String, Any>> {
        val cleanText = text.trim()
        if (cleanText.isEmpty()) return listMaps()
        val cleanLabel = label.trim()
        val now = System.currentTimeMillis()
        if (!id.isNullOrBlank()) {
            val idx = items.indexOfFirst { it.id == id }
            if (idx >= 0) {
                items[idx] = items[idx].copy(label = cleanLabel, text = cleanText)
            } else {
                items.add(0, PhraseRecord(id, cleanLabel, cleanText, now))
            }
        } else {
            items.add(0, PhraseRecord(UUID.randomUUID().toString(), cleanLabel, cleanText, now))
        }
        val maps = listMaps()
        persistAsync(items.toList())
        broadcast(maps, origin)
        return maps
    }

    @Synchronized
    fun delete(id: String, origin: String): List<Map<String, Any>> {
        val removed = items.removeAll { it.id == id }
        val maps = listMaps()
        if (removed) {
            persistAsync(items.toList())
            broadcast(maps, origin)
        }
        return maps
    }

    fun attachChannel(messenger: BinaryMessenger, origin: String): AutoCloseable {
        val channel = MethodChannel(messenger, CHANNEL_NAME)
        val listener = object : Listener {
            override val origin: String = origin
            override fun onPhrasesChanged(items: List<Map<String, Any>>) {
                channel.invokeMethod("onPhrasesChanged", items)
            }
        }
        listeners.addIfAbsent(listener)
        channel.setMethodCallHandler { call: MethodCall, result: MethodChannel.Result ->
            when (call.method) {
                "listPhrases" -> result.success(listMaps())
                "upsertPhrase" -> {
                    val id = call.argument<String>("id")
                    val label = call.argument<String>("label") ?: ""
                    val text = call.argument<String>("text") ?: ""
                    result.success(upsert(id, label, text, origin))
                }
                "deletePhrase" -> {
                    val id = call.argument<String>("id")
                    if (id == null) {
                        result.error("INVALID_ARGS", "Missing id", null)
                    } else {
                        result.success(delete(id, origin))
                    }
                }
                else -> result.notImplemented()
            }
        }
        return AutoCloseable {
            listeners.remove(listener)
            channel.setMethodCallHandler(null)
        }
    }

    private fun broadcast(maps: List<Map<String, Any>>, senderOrigin: String) {
        val snapshot = listeners.toList()
        val publishedRevision = revision
        val task = Runnable {
            if (revision != publishedRevision) return@Runnable
            for (listener in snapshot) {
                if (listener.origin == senderOrigin) continue
                try {
                    listener.onPhrasesChanged(maps)
                } catch (e: Exception) {
                    Log.w(TAG, "Failed to push phrases to ${listener.origin}", e)
                }
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) task.run() else mainHandler.post(task)
    }

    private fun loadFromDisk(file: File) {
        try {
            val arr = JSONArray(file.readText(Charsets.UTF_8))
            items.clear()
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                PhraseRecord.fromJson(obj)?.let(items::add)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Ignoring unreadable phrases file", e)
        }
    }

    internal fun parseBackup(text: String): List<PhraseRecord> {
        val arr = JSONArray(text)
        val ids = mutableSetOf<String>()
        return List(arr.length()) { i ->
            val item = requireNotNull(PhraseRecord.fromJson(arr.getJSONObject(i)))
            require(ids.add(item.id))
            item
        }
    }

    @Synchronized
    internal fun publishBackup(snapshot: List<PhraseRecord>) {
        items.clear()
        items.addAll(snapshot)
        revision++
        broadcast(listMaps(), "restore")
    }

    private fun persistAsync(snapshot: List<PhraseRecord>) {
        revision++
        BoximeSettingsStore.ioExecutor.execute {
            try {
                val arr = JSONArray()
                for (item in snapshot) arr.put(item.toJson())
                files.write(BackupFiles.PHRASES, arr.toString())
            } catch (e: Exception) {
                Log.e(TAG, "Failed to persist phrases", e)
            }
        }
    }
}
