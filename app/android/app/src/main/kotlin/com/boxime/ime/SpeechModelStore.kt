package com.boxime.ime

import org.apache.commons.compress.archivers.tar.TarArchiveInputStream
import org.apache.commons.compress.compressors.bzip2.BZip2CompressorInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest

/** Only the private managed directory belongs to this installer. Manual speech/ files stay intact. */
internal class SpeechModelStore(private val root: File) {
    companion object {
        const val ARCHIVE_NAME = "sherpa-onnx-streaming-zipformer-bilingual-zh-en-2023-02-20.tar.bz2"
        const val ARCHIVE_BYTES = 511_274_346L
        const val ARCHIVE_SHA256 = "27ffbd9ee24ad186d99acc2f6354d7992b27bcab490812510665fa8f9389c5f8"
        val FILES = setOf(
            "tokens.txt",
            "encoder-epoch-99-avg-1.int8.onnx",
            "decoder-epoch-99-avg-1.int8.onnx",
            "joiner-epoch-99-avg-1.int8.onnx",
        )
    }

    private val active = File(root, "active")
    private val previous = File(root, "previous")
    private val stage = File(root, "staging")
    private val archive = File(root, "download.tmp")

    fun current(): File {
        if (!active.exists() && previous.isDirectory) check(previous.renameTo(active))
        return active
    }

    fun delete() {
        check(previous.deleteRecursively() && active.deleteRecursively())
        check(stage.deleteRecursively())
        check(!archive.exists() || archive.delete())
    }

    fun install(input: InputStream, progress: (Double) -> Unit) {
        check(root.isDirectory || root.mkdirs())
        current()
        check(previous.deleteRecursively() && stage.deleteRecursively() && stage.mkdir())
        try {
            val sha256 = MessageDigest.getInstance("SHA-256")
            var copied = 0L
            archive.outputStream().use { output ->
                val buf = ByteArray(128 * 1024)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    copied += n
                    if (copied > ARCHIVE_BYTES) throw InvalidSpeechModel()
                    sha256.update(buf, 0, n)
                    output.write(buf, 0, n)
                    progress(0.7 * copied / ARCHIVE_BYTES)
                }
            }
            val hash = sha256.digest().joinToString("") { "%02x".format(it) }
            if (copied != ARCHIVE_BYTES || hash != ARCHIVE_SHA256) throw InvalidSpeechModel()
            archive.inputStream().buffered(128 * 1024).use { raw ->
                TarArchiveInputStream(BZip2CompressorInputStream(raw)).use { tar ->
                    while (true) {
                        val entry = tar.nextEntry ?: break
                        if (!entry.isFile || entry.isSymbolicLink || entry.isLink) continue
                        val name = File(entry.name).name
                        if (name !in FILES) continue
                        val file = File(stage, name)
                        check(!file.exists() && entry.size > 64)
                        file.outputStream().use { check(tar.copyTo(it, 128 * 1024) == entry.size) }
                        progress(0.7 + 0.29 * (stage.list()?.size ?: 0) / FILES.size)
                    }
                }
            }
            check(FILES.all { File(stage, it).isFile })
            if (active.exists()) check(active.renameTo(previous))
            if (!stage.renameTo(active)) {
                current()
                throw IOException("Cannot activate speech model")
            }
            previous.deleteRecursively()
            progress(1.0)
        } finally {
            archive.delete()
            stage.deleteRecursively()
        }
    }
}

internal class InvalidSpeechModel : IOException()
