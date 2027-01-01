package com.boxime.ime

import java.io.Closeable
import java.io.File
import java.io.InputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption.ATOMIC_MOVE
import java.nio.file.StandardCopyOption.REPLACE_EXISTING
import java.util.zip.ZipInputStream

/** No destination is opened for writing. A live Rust reader may still map it. */
internal class SchemeImport(
    directory: File,
    private val validate: (File) -> Boolean,
    private val byteLimit: Long = MAX_BYTES,
) : Closeable {
    private val root = directory.canonicalFile
    private val work = Files.createTempDirectory(checkNotNull(root.parentFile).toPath(), ".boxime-import-").toFile()
    private val files = linkedMapOf<File, File>()
    private val paths = hashSetOf<String>()
    var bytes = 0L
        private set
    private var keepBackup = false

    companion object {
        const val MAX_ENTRIES = 4096
        const val MAX_BYTES = 512L * 1024 * 1024
        private val deployLock = Any()

        fun checkName(name: String): String {
            require(name.isNotBlank() && name != "." && name != ".." && name.toByteArray().size <= 255 &&
                name.none { it == '/' || it == '\\' || it.isISOControl() }) { "文件名无效" }
            return name
        }

        private fun replace(source: File, target: File) {
            Files.move(source.toPath(), target.toPath(), ATOMIC_MOVE, REPLACE_EXISTING)
        }
    }

    private fun target(relative: String): File {
        val parts = relative.split('/')
        require(parts.size <= 24) { "方案目录超过 24 层" }
        parts.forEach(::checkName)
        val file = File(root, relative)
        require(!Files.isSymbolicLink(file.toPath()) && file == file.canonicalFile) { "方案目录包含链接" }
        return file
    }

    fun document(name: String, stream: InputStream?): File? {
        val lower = checkName(name).lowercase()
        val input = checkNotNull(stream) { "无法读取所选文件" }
        if (lower.endsWith(".zip")) {
            ZipInputStream(input.buffered()).use { zip ->
                var count = 0
                while (true) {
                    val entry = zip.nextEntry ?: break
                    require(++count <= MAX_ENTRIES) { "压缩包条目过多" }
                    require(entry.name != SchemeBackup.MANIFEST) { "请从「恢复方案备份」打开此文件" }
                    if (entry.isDirectory) {
                        target(entry.name.removeSuffix("/"))
                        require(zip.read() == -1) { "压缩包目录损坏" }
                    } else {
                        add(entry.name, zip)
                    }
                    zip.closeEntry()
                }
            }
            return null
        }
        val path = when {
            lower.endsWith(".dict.yaml") -> "dicts/$name"
            lower.endsWith(".txt") && "emoji" in lower -> "opencc/$name"
            else -> name
        }
        return add(path, input)
    }

    fun add(relative: String, input: InputStream): File {
        val dest = target(relative)
        // External storage may alias file names differing only by case.
        require(files.size < MAX_ENTRIES && paths.add(relative.lowercase())) { "文件数量过多或路径重复" }
        val staged = File(work, "new-${files.size}")
        staged.outputStream().buffered().use { output ->
            val buffer = ByteArray(65536)
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                bytes += n
                require(bytes <= byteLimit) { "导入文件总大小超过限制" }
                output.write(buffer, 0, n)
            }
        }
        if (dest.extension.equals("bxlex", ignoreCase = true)) {
            require(validate(staged)) { "词库已损坏或版本不兼容" }
        }
        files[dest] = staged
        return dest
    }

    fun install(include: (File, File) -> Boolean = { _, _ -> true }): Int = synchronized(deployLock) {
        require(files.isNotEmpty() && bytes > 0) { "没有可导入的内容" }
        // Run every preview freshness check before replacing the first file.
        val selected = files.filter { (dest, staged) -> include(dest, staged) }
        val installed = mutableListOf<Pair<File, File?>>()
        try {
            for ((dest, staged) in selected) {
                val parent = checkNotNull(dest.parentFile)
                check((parent.isDirectory || parent.mkdirs()) && dest == dest.canonicalFile) { "无法创建目标目录" }
                val backup = if (dest.exists()) {
                    require(dest.isFile) { "已有同名目录" }
                    dest.copyTo(File(work, "old-${installed.size}"))
                } else null
                replace(staged, dest)
                installed.add(dest to backup)
            }
        } catch (error: Exception) {
            for ((dest, backup) in installed.asReversed()) {
                try {
                    if (backup == null) Files.deleteIfExists(dest.toPath()) else replace(backup, dest)
                } catch (recovery: Exception) {
                    keepBackup = true
                    error.addSuppressed(recovery)
                }
            }
            if (keepBackup) throw IllegalStateException("回滚失败，原文件备份保留在 ${work.name}", error)
            throw error
        }
        installed.size
    }

    override fun close() {
        if (!keepBackup) work.deleteRecursively()
    }
}
