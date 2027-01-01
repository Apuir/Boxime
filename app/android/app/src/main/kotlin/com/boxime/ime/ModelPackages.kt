package com.boxime.ime

import android.content.Context
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.system.Os
import android.system.OsConstants
import androidx.documentfile.provider.DocumentFile
import java.io.File
import java.io.InputStream
import java.util.UUID

/** A single rename publishes the active and previous immutable directories together. */
internal class ModelPackages(private val root: File) {
    private val index get() = File(root, "active")
    private val validId = Regex("slot-[0-9a-f-]{36}")
    private fun slots(): List<File> {
        if (!index.isFile) return emptyList()
        val ids = index.readLines()
        check(ids.size <= 2 && ids.distinct().size == ids.size && ids.all(validId::matches))
        return ids.map { File(root, it) }
    }

    fun current(): File? = slots().firstOrNull()?.takeIf(File::isDirectory)
    fun status(): Map<String, Any> = synchronized(lock) {
        val slots = slots()
        mapOf(
            "managed" to slots.isNotEmpty(),
            "rollback" to (slots.size == 2 && slots.last().isDirectory),
            "managedBytes" to slots.sumOf { slot -> slot.listFiles()?.sumOf { it.length() } ?: 0L },
        )
    }

    private fun publish(next: List<File>) {
        val pending = File(root, "pending")
        pending.outputStream().use { stream ->
            stream.write(next.joinToString("\n") { it.name }.toByteArray())
            stream.fd.sync()
        }
        check(pending.renameTo(index))
        root.listFiles()?.filter { validId.matches(it.name) && it !in next }?.forEach {
            it.deleteRecursively()
        }
    }

    fun rollback(checkFiles: (File) -> Boolean = ::validate) = synchronized(lock) {
        val previous = slots()
        check(previous.size == 2 && checkFiles(previous.last()))
        publish(previous.reversed())
    }

    fun uninstall() = synchronized(lock) {
        if (root.isDirectory) publish(emptyList())
    }

    fun importTree(context: Context, uri: Uri) {
        val folder = checkNotNull(DocumentFile.fromTreeUri(context, uri))
        val files = folder.listFiles().filter { it.isFile }.mapNotNull { file ->
            val name = file.name ?: return@mapNotNull null
            if (!allowed.matches(name)) return@mapNotNull null
            name to { checkNotNull(context.contentResolver.openInputStream(file.uri)) }
        }
        install(files, ::validate)
    }

    fun install(files: List<Pair<String, () -> InputStream>>, checkFiles: (File) -> Boolean) =
        synchronized(lock) {
            require(files.size in 1..24)
            val existing = slots()
            val dir = File(root, "slot-" + UUID.randomUUID())
            check(dir.mkdirs())
            try {
                var total = 0L
                val buffer = ByteArray(64 * 1024)
                for ((name, open) in files) {
                    require(allowed.matches(name))
                    val dest = File(dir, name)
                    require(dest.createNewFile())
                    val max = when {
                        name == "manifest.json" || name == "buckets.json" -> 1024 * 1024L
                        name.endsWith(".json") -> 8 * 1024 * 1024L
                        else -> 512 * 1024 * 1024L
                    }
                    var bytes = 0L
                    open().use { input ->
                        dest.outputStream().use { out ->
                            while (true) {
                                val n = input.read(buffer)
                                if (n < 0) break
                                bytes += n
                                total += n
                                require(bytes <= max && total <= 768 * 1024 * 1024L)
                                out.write(buffer, 0, n)
                            }
                            out.fd.sync()
                        }
                    }
                    require(bytes > 0)
                }
                check(checkFiles(dir))
                publish(listOf(dir) + existing.take(1))
            } catch (failure: Throwable) {
                if (current() != dir) dir.deleteRecursively()
                throw failure
            }
        }

    private fun validate(dir: File): Boolean {
        System.loadLibrary("boxime_ffi")
        val fd = Os.open(dir.path, OsConstants.O_RDONLY, 0)
        return try {
            ParcelFileDescriptor.dup(fd).use { validateDirectory(it.fd) }
        } finally {
            Os.close(fd)
        }
    }

    private external fun validateDirectory(fd: Int): Boolean

    companion object {
        private val lock = Any()
        private val allowed = Regex("""(?:daily\.bxlm|[a-zA-Z0-9_-][a-zA-Z0-9_.-]{0,95}\.(?:onnx|json))""")
    }
}
