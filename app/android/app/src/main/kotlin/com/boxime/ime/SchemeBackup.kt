package com.boxime.ime

import java.io.Closeable
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.nio.file.Files
import java.security.MessageDigest
import java.util.UUID
import java.util.zip.Deflater
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream

/** Portable source files only. Built dictionaries, user databases and sync state stay local. */
internal class SchemeBackup private constructor(
    private val batch: SchemeImport,
    private val entries: Map<File, Entry>,
    private val bytes: Long,
) : Closeable {
    private data class Stamp(val size: Long, val sha256: String)
    private data class Entry(val path: String, val old: Stamp?, val incoming: Stamp)
    val token: String = UUID.randomUUID().toString()

    fun preview(): Map<String, Any> {
        val changed = entries.values.filter { it.old != null && it.incoming != it.old }
        return mapOf(
            "token" to token,
            "count" to entries.size,
            "bytes" to bytes,
            "added" to entries.values.count { it.old == null },
            "conflicts" to changed.size,
            "examples" to changed.take(5).map { it.path },
        )
    }

    fun apply(overwrite: Boolean): Int = batch.install { target, staged ->
        val entry = entries.getValue(target)
        val selected = entry.old == null || (overwrite && entry.old != entry.incoming)
        if (selected) {
            check(stamp(staged) == entry.incoming) { "临时备份内容已变化，请重新选择备份" }
            check(stamp(target) == entry.old) { "预览后方案文件有变化，请重新选择备份" }
        }
        selected
    }

    override fun close() = batch.close()

    companion object {
        const val MANIFEST = ".boxime-scheme-v1"
        private const val MAX_MANIFEST = 2 * 1024 * 1024
        private val extensions = setOf(
            "yaml", "yml", "lua", "txt", "json", "tsv", "csv", "dict", "ocd", "ocd2",
            "bin", "md", "jpg", "jpeg", "webp", "png", "ini", "conf", "plist", "gram",
        )

        private fun portable(path: String, dir: Boolean = false): Boolean {
            val parts = path.lowercase().split('/')
            if (parts.any {
                it.startsWith('.') || it == "build" || it == "sync" || it.endsWith(".userdb") ||
                    it.endsWith(".userdb.txt") || it == "installation.yaml" || it == "user.yaml"
            }) return false
            return dir || parts.last().substringAfterLast('.', "") in extensions
        }

        private fun stamp(file: File): Stamp? {
            require(!Files.isSymbolicLink(file.toPath()) && file == file.canonicalFile)
            if (!file.exists()) return null
            require(file.isFile && file.length() <= SchemeImport.MAX_BYTES)
            val digest = MessageDigest.getInstance("SHA-256")
            var size = 0L
            file.inputStream().use { stream ->
                val buffer = ByteArray(65536)
                while (true) {
                    val n = stream.read(buffer)
                    if (n < 0) break
                    size += n
                    require(size <= SchemeImport.MAX_BYTES)
                    digest.update(buffer, 0, n)
                }
            }
            return Stamp(size, digest.hex())
        }

        private fun MessageDigest.hex() = digest().joinToString("") { (it.toInt() and 255).toString(16).padStart(2, '0') }

        private fun StringBuilder.record(path: String, stamp: Stamp) {
            append(path).append('\t').append(stamp.size).append('\t').append(stamp.sha256).append('\n')
            require(length <= MAX_MANIFEST)
        }

        fun export(directory: File, output: OutputStream): Int {
            val root = directory.canonicalFile
            val manifest = StringBuilder()
            val paths = hashSetOf<String>()
            var count = 0
            var total = 0L
            val digest = MessageDigest.getInstance("SHA-256")
            val buffer = ByteArray(65536)
            ZipOutputStream(output.buffered(65536)).use { zip ->
                zip.setLevel(Deflater.BEST_SPEED)
                fun visit(folder: File, depth: Int) {
                    val files = checkNotNull(folder.listFiles()) { "无法读取方案目录" }
                    for (file in files.sortedBy { it.name }) {
                        val path = file.relativeTo(root).invariantSeparatorsPath
                        if (!portable(path, file.isDirectory)) continue
                        require(depth <= 24 && !Files.isSymbolicLink(file.toPath()) && file == file.canonicalFile)
                        SchemeImport.checkName(file.name)
                        if (file.isDirectory) {
                            visit(file, depth + 1)
                            continue
                        }
                        require(file.isFile && ++count <= SchemeImport.MAX_ENTRIES && paths.add(path.lowercase()))
                        val entry = ZipEntry(path)
                        val modified = file.lastModified()
                        val before = total
                        zip.putNextEntry(entry)
                        file.inputStream().use { stream ->
                            while (true) {
                                val n = stream.read(buffer)
                                if (n < 0) break
                                total += n
                                require(total <= SchemeImport.MAX_BYTES)
                                digest.update(buffer, 0, n)
                                zip.write(buffer, 0, n)
                            }
                        }
                        zip.closeEntry()
                        require(file.lastModified() == modified && total - before == file.length())
                        manifest.record(path, Stamp(total - before, digest.hex()))
                    }
                }
                visit(root, 1)
                require(count > 0 && total > 0)
                val index = manifest.toString().toByteArray()
                require(index.size <= MAX_MANIFEST)
                zip.putNextEntry(ZipEntry(MANIFEST))
                zip.write(index)
                zip.closeEntry()
            }
            return count
        }

        private fun prepare(
            directory: File,
            transfer: ((String, InputStream) -> Stamp) -> Unit,
        ): SchemeBackup {
            val batch = SchemeImport(directory, { false })
            try {
                val entries = linkedMapOf<File, Entry>()
                var localBytes = 0L
                transfer { path, stream ->
                    val before = batch.bytes
                    val digest = MessageDigest.getInstance("SHA-256")
                    val target = batch.add(path, java.security.DigestInputStream(stream, digest))
                    val incoming = Stamp(batch.bytes - before, digest.hex())
                    localBytes += target.length()
                    require(localBytes <= SchemeImport.MAX_BYTES)
                    entries[target] = Entry(path, stamp(target), incoming)
                    incoming
                }
                require(batch.bytes > 0)
                return SchemeBackup(batch, entries, batch.bytes)
            } catch (error: Exception) {
                batch.close()
                throw error
            }
        }

        fun starter(directory: File, paths: Sequence<String>, source: (String) -> InputStream) =
            prepare(directory) { add ->
                for (path in paths.filter { portable(it) }) {
                    source(path).use { add(path, it) }
                }
            }

        fun open(directory: File, input: InputStream) = prepare(directory) { add ->
            val manifest = StringBuilder()
            ZipInputStream(input.buffered(65536)).use { zip ->
                while (true) {
                    val entry = checkNotNull(zip.nextEntry) { "方案备份缺少清单" }
                    if (entry.name == MANIFEST) {
                        val expected = manifest.toString().toByteArray()
                        require(expected.size <= MAX_MANIFEST)
                        val actual = ByteArray(expected.size)
                        java.io.DataInputStream(zip).readFully(actual)
                        require(actual.contentEquals(expected) && zip.read() == -1 && zip.nextEntry == null)
                        break
                    }
                    require(!entry.isDirectory && portable(entry.name))
                    manifest.record(entry.name, add(entry.name, zip))
                    zip.closeEntry()
                }
            }
        }
    }
}
