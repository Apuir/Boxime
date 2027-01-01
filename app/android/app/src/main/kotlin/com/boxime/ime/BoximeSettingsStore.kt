package com.boxime.ime

import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong

/**
 * Single source of truth for persisted Boxime settings shared across the
 * MainActivity Flutter isolate, the IME Flutter isolate, and native IMS window logic.
 */
object BoximeSettingsStore {
    const val CHANNEL_NAME = "com.boxime.ime/settings"
    private const val TAG = "BoximeSettingsStore"

    interface Listener {
        val origin: String
        fun onSettingsChanged(json: String?, revision: Long)
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    internal val ioExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "boxime-settings-io").apply { isDaemon = true }
    }
    private val listeners = CopyOnWriteArrayList<Listener>()
    private val revisionCounter = AtomicLong(0L)

    @Volatile
    private var initialized = false

    @Volatile
    private lateinit var files: BackupFiles

    @Volatile
    private var cachedJson: String? = null

    @Synchronized
    fun init(filesDir: File) {
        if (initialized) return
        files = BackupFiles(filesDir)
        try {
            files.recover()
        } catch (_: Exception) {
            Log.e(TAG, "Restore recovery pending")
        }
        cachedJson = files.original(BackupFiles.SETTINGS)?.let(::readValidatedFile)
        if (cachedJson != null) {
            revisionCounter.compareAndSet(0L, 1L)
        }
        initialized = true
    }

    fun currentJson(): String? = cachedJson

    fun currentRevision(): Long = revisionCounter.get()

    fun addListener(listener: Listener) {
        listeners.addIfAbsent(listener)
    }

    fun removeListener(listener: Listener) {
        listeners.remove(listener)
    }

    @Synchronized
    fun save(json: String, origin: String): Long {
        if (!isValidJsonObject(json)) {
            Log.w(TAG, "Rejected malformed settings payload from $origin")
            return revisionCounter.get()
        }
        if (json == cachedJson) {
            return revisionCounter.get()
        }
        cachedJson = json
        val nextRev = revisionCounter.incrementAndGet()
        persistAsync(json)
        broadcast(json, nextRev, origin)
        return nextRev
    }

    @Synchronized
    fun reset(origin: String): Long {
        if (cachedJson == null && (!initialized || files.original(BackupFiles.SETTINGS)?.exists() != true)) {
            return revisionCounter.get()
        }
        cachedJson = null
        val nextRev = revisionCounter.incrementAndGet()
        persistAsync(null)
        broadcast(null, nextRev, origin)
        return nextRev
    }

    fun attachChannel(messenger: BinaryMessenger, origin: String): AutoCloseable {
        val channel = MethodChannel(messenger, CHANNEL_NAME)
        val listener = object : Listener {
            override val origin: String = origin
            override fun onSettingsChanged(json: String?, revision: Long) {
                channel.invokeMethod(
                    "onSettingsChanged",
                    mapOf("json" to json, "revision" to revision)
                )
            }
        }
        addListener(listener)
        channel.setMethodCallHandler { call: MethodCall, result: MethodChannel.Result ->
            when (call.method) {
                "backupSnapshot" -> result.success(backupSnapshot())
                "restoreSections" -> restoreSections(call, result)
                "loadSettings" -> {
                    result.success(
                        mapOf(
                            "json" to currentJson(),
                            "revision" to currentRevision()
                        )
                    )
                }
                "saveSettings" -> {
                    val payload = call.argument<String>("json")
                    if (payload == null) {
                        result.error("INVALID_ARGS", "Missing json payload", null)
                    } else {
                        val rev = save(payload, origin)
                        result.success(mapOf("revision" to rev))
                    }
                }
                "resetSettings" -> {
                    val rev = reset(origin)
                    result.success(mapOf("revision" to rev))
                }
                else -> result.notImplemented()
            }
        }
        return AutoCloseable {
            removeListener(listener)
            channel.setMethodCallHandler(null)
        }
    }

    private fun broadcast(json: String?, revision: Long, senderOrigin: String) {
        val snapshot = listeners.toList()
        val notifyTask = Runnable {
            for (listener in snapshot) {
                if (listener.origin == senderOrigin) continue
                try {
                    listener.onSettingsChanged(json, revision)
                } catch (e: Exception) {
                    Log.w(TAG, "Failed to push settings update to ${listener.origin}", e)
                }
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            notifyTask.run()
        } else {
            mainHandler.post(notifyTask)
        }
    }

    private fun persistAsync(json: String?) {
        if (!initialized) return
        ioExecutor.execute {
            try {
                files.write(BackupFiles.SETTINGS, json)
            } catch (e: Exception) {
                Log.e(TAG, "Failed to persist settings", e)
            }
        }
    }

    private class StalePreview : Exception()

    @Synchronized
    private fun backupSnapshot() = synchronized(BoximePhraseStore) {
        mapOf(
            "revision" to currentRevision(),
            "json" to cachedJson,
            "phraseRevision" to BoximePhraseStore.revision,
            "phrases" to BoximePhraseStore.listMaps()
        )
    }

    private fun restoreSections(call: MethodCall, result: MethodChannel.Result) {
        ioExecutor.execute {
            try {
                val json = call.argument<String>("json")
                val rawPhrases = call.argument<String>("phrases")
                require(json == null || isValidJsonObject(json))
                val phrases = rawPhrases?.let(BoximePhraseStore::parseBackup)
                val expected = call.argument<Number>("revision")?.toLong()
                val expectedPhrases = call.argument<Number>("phraseRevision")?.toLong()
                fun checkRevision() {
                    if (json != null && currentRevision() != expected ||
                        phrases != null && BoximePhraseStore.revision != expectedPhrases
                    ) throw StalePreview()
                }

                checkRevision()
                files.restore(json, rawPhrases) { commit ->
                    synchronized(this) {
                        synchronized(BoximePhraseStore) {
                            checkRevision()
                            commit()
                            // Include the initiating Flutter isolate in the normal live update.
                            if (json != null) {
                                cachedJson = json
                                broadcast(json, revisionCounter.incrementAndGet(), "restore")
                            }
                            if (phrases != null) BoximePhraseStore.publishBackup(phrases)
                        }
                    }
                }
                mainHandler.post { result.success(true) }
            } catch (_: StalePreview) {
                mainHandler.post { result.error("STALE", "预览后数据有变化，请重新选择备份", null) }
            } catch (_: Exception) {
                mainHandler.post { result.error("RESTORE", "恢复失败，请检查可用空间后重试", null) }
            }
        }
    }

    private fun readValidatedFile(file: File): String? {
        if (!file.isFile) return null
        return try {
            val text = file.readText(Charsets.UTF_8)
            if (isValidJsonObject(text)) text else null
        } catch (e: Exception) {
            Log.w(TAG, "Ignoring unreadable settings file", e)
            null
        }
    }

    private fun isValidJsonObject(text: String): Boolean {
        return try {
            JSONObject(text)
            true
        } catch (_: Exception) {
            false
        }
    }
}
