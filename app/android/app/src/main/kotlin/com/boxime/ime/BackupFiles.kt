package com.boxime.ime

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption.ATOMIC_MOVE
import java.nio.file.StandardCopyOption.REPLACE_EXISTING

/** All writers share one queue. A pending directory always belongs to an uncommitted restore. */
internal class BackupFiles(private val dir: File) {
    companion object {
        const val SETTINGS = "boxime_settings.json"
        const val PHRASES = "boxime_phrases.json"
        private val targets = listOf(SETTINGS, PHRASES)

        private fun move(src: File, dst: File) {
            Files.move(src.toPath(), dst.toPath(), ATOMIC_MOVE, REPLACE_EXISTING)
        }

        private fun stage(file: File, text: String) {
            file.outputStream().use {
                it.write(text.toByteArray(Charsets.UTF_8))
                it.fd.sync()
            }
        }
    }

    private val pending = File(dir, ".restore-pending")
    private val committed = File(dir, ".restore-committed")

    fun recover() {
        if (pending.exists()) {
            for (name in targets) {
                val old = File(pending, "$name.old")
                val target = File(dir, name)
                if (old.isFile) move(old, target)
                if (File(pending, "$name.absent").exists()) Files.deleteIfExists(target.toPath())
            }
            if (!pending.deleteRecursively()) throw IOException("Restore cleanup failed")
        }
        committed.deleteRecursively()
    }

    // Startup can still show the original data if the filesystem is temporarily read-only.
    fun original(name: String): File? {
        val old = File(pending, "$name.old")
        return when {
            old.isFile -> old
            File(pending, "$name.absent").exists() -> null
            else -> File(dir, name)
        }
    }

    fun write(name: String, text: String?) {
        if (pending.exists()) recover()
        val target = File(dir, name)
        if (text == null) {
            Files.deleteIfExists(target.toPath())
            return
        }
        val tmp = File(dir, "$name.tmp")
        try {
            stage(tmp, text)
            move(tmp, target)
        } finally {
            tmp.delete()
        }
    }

    /** The caller checks live revisions and updates both caches around the single commit rename. */
    fun restore(settings: String?, phrases: String?, publish: (commit: () -> Unit) -> Unit) {
        require(settings != null || phrases != null)
        recover()
        if (!pending.mkdir()) throw IOException("Cannot begin restore")
        val changes = mapOf(SETTINGS to settings, PHRASES to phrases).filterValues { it != null }
        try {
            for ((name, content) in changes) stage(File(pending, "$name.new"), content!!)
            for (name in changes.keys) {
                val target = File(dir, name)
                if (target.exists()) {
                    if (!target.isFile) throw IOException("Invalid restore target")
                    move(target, File(pending, "$name.old"))
                } else {
                    Files.createFile(File(pending, "$name.absent").toPath())
                }
                move(File(pending, "$name.new"), target)
            }
            publish { move(pending, committed) }
            check(!pending.exists())
        } catch (e: Exception) {
            recover()
            throw e
        }
        committed.deleteRecursively()
    }
}
