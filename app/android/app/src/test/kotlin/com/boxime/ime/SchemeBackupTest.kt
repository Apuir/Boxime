package com.boxime.ime

import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class SchemeBackupTest {
    @get:Rule val tmp = TemporaryFolder()

    private fun File.add(path: String, contents: String = "词典") = File(this, path).apply {
        parentFile!!.mkdirs()
        writeText(contents)
    }

    private fun export(root: File, expected: Int): ByteArray {
        val output = ByteArrayOutputStream()
        assertEquals(expected, SchemeBackup.export(root, output))
        return output.toByteArray()
    }

    @Test fun portableSourcesRoundTripWithoutGeneratedOrPrivateData() {
        val root = tmp.newFolder()
        val includes = listOf(
            "万象.schema.yaml", "custom/拼音.custom.yaml", "dicts/words.dict.yaml", "opencc/variant.ocd2",
            "lua/data/table.bin", "lua/filter.lua", "input.boxime.tsv", "empty.txt",
        )
        val private = listOf(
            ".hidden.yaml", "build/cache.yaml", "sync/words.txt", "app.userdb/state.txt",
            "installation.yaml", "user.yaml", "predict.userdb.txt", "lex.bxlex", "archive.zip",
        )
        for (path in includes + private) root.add(path, if (path == "empty.txt") "" else path)
        val dest = tmp.newFolder()
        SchemeBackup.open(dest, export(root, includes.size).inputStream()).use { backup ->
            assertEquals(includes.size, backup.preview()["added"])
            assertTrue(dest.list()!!.isEmpty())
            assertEquals(includes.size, backup.apply(false))
        }
        for (path in includes) assertEquals(File(root, path).readText(), File(dest, path).readText())
        for (path in private) assertFalse(File(dest, path).exists())
    }

    @Test fun previewCancelKeepLocalAndOverwrite() {
        val root = tmp.newFolder()
        root.add("same.yaml")
        root.add("different.yaml", "incoming")
        root.add("added.yaml")
        val zip = export(root, 3)
        val dest = tmp.newFolder()
        val old = dest.add("different.yaml", "local")
        dest.add("same.yaml")
        dest.add("other.yaml")
        SchemeBackup.open(dest, zip.inputStream()).use {
            assertEquals(1, it.preview()["conflicts"])
            assertEquals(listOf("different.yaml"), it.preview()["examples"])
        }
        assertFalse(File(dest, "added.yaml").exists())
        SchemeBackup.open(dest, zip.inputStream()).use { assertEquals(1, it.apply(false)) }
        assertEquals("local", old.readText())
        SchemeBackup.open(dest, zip.inputStream()).use { assertEquals(1, it.apply(true)) }
        assertEquals("incoming", old.readText())
        assertTrue(File(dest, "other.yaml").exists())
        SchemeBackup.open(dest, zip.inputStream()).use { assertEquals(0, it.apply(true)) }
        assertEquals(2, tmp.root.list()!!.size)
    }

    @Test fun localEditAfterPreviewAbortsBeforeFirstReplacement() {
        val root = tmp.newFolder()
        root.add("a.yaml")
        root.add("b.yaml")
        val dest = tmp.newFolder()
        val old = dest.add("b.yaml", "old")
        SchemeBackup.open(dest, export(root, 2).inputStream()).use {
            old.writeText("new")
            assertThrows(IllegalStateException::class.java) { it.apply(true) }
        }
        assertEquals("new", old.readText())
        assertFalse(File(dest, "a.yaml").exists())
    }

    @Test fun starterRestoresOnlyAfterConfirmationAndNeverTouchesPrivateFiles() {
        val directory = tmp.newFolder()
        val custom = directory.add("default.yaml", "local")
        val database = directory.add("lua/data/predict.userdb.txt", "private")
        val lexicon = directory.add("build/old.bxlex", "active")
        val paths = sequenceOf("default.yaml", "new.yaml", "lua/data/predict.userdb.txt", "build/old.bxlex")
        fun starter() = SchemeBackup.starter(directory, paths) { "starter".byteInputStream() }
        starter().use {
            assertEquals(1, it.preview()["conflicts"])
            assertEquals(1, it.preview()["added"])
        }
        assertEquals("local", custom.readText())
        assertFalse(File(directory, "new.yaml").exists())
        starter().use { assertEquals(1, it.apply(false)) }
        assertEquals("local", custom.readText())
        starter().use { assertEquals(1, it.apply(true)) }
        assertEquals("starter", custom.readText())
        assertEquals("private", database.readText())
        assertEquals("active", lexicon.readText())
    }

    @Test fun missingStarterAssetAbortsBeforeFirstReplacement() {
        val directory = tmp.newFolder()
        val original = directory.add("default.yaml", "local")
        assertThrows(java.io.IOException::class.java) {
            SchemeBackup.starter(directory, sequenceOf("default.yaml", "missing.yaml")) {
                if (it == "missing.yaml") throw java.io.IOException()
                "starter".byteInputStream()
            }
        }
        assertEquals("local", original.readText())
        assertEquals(1, tmp.root.list()!!.size)
    }

    @Test fun rejectsSymlinksAndUnsafeOrIncompleteArchives() {
        val root = tmp.newFolder()
        val target = tmp.newFile().apply { writeText("private") }
        Files.createSymbolicLink(File(root, "link.yaml").toPath(), target.toPath())
        assertThrows(IllegalArgumentException::class.java) { export(root, 1) }
        val dest = tmp.newFolder()
        for (name in listOf("../a.yaml", "build/a.yaml", "evil.so", "missing-manifest.yaml", "bad-index.yaml")) {
            val bytes = ByteArrayOutputStream()
            ZipOutputStream(bytes).use { out ->
                out.putNextEntry(ZipEntry(name))
                out.write("test".toByteArray())
                out.closeEntry()
                if (name == "bad-index.yaml") {
                    out.putNextEntry(ZipEntry(SchemeBackup.MANIFEST))
                    out.write("wrong".toByteArray())
                    out.closeEntry()
                }
            }
            assertThrows(Exception::class.java) { SchemeBackup.open(dest, bytes.toByteArray().inputStream()) }
        }
        assertTrue(dest.list()!!.isEmpty())
        assertFalse(File(tmp.root, "a.yaml").exists())
    }

    @Test fun stagedAndRepackedChangesFailBeforeReplacingFiles() {
        val root = tmp.newFolder()
        root.add("a.yaml", "original")
        val backup = export(root, 1)
        val destination = tmp.newFolder()
        val local = destination.add("a.yaml", "local")
        val altered = ByteArrayOutputStream()
        ZipInputStream(backup.inputStream()).use { input ->
            ZipOutputStream(altered).use { out ->
                while (true) {
                    val entry = input.nextEntry ?: break
                    out.putNextEntry(ZipEntry(entry.name))
                    if (entry.name == "a.yaml") out.write("modified".toByteArray()) else input.copyTo(out)
                    out.closeEntry()
                }
            }
        }
        assertThrows(IllegalArgumentException::class.java) {
            SchemeBackup.open(destination, altered.toByteArray().inputStream())
        }
        SchemeBackup.open(destination, backup.inputStream()).use { preview ->
            val staged = tmp.root.listFiles()!!.single { it.name.startsWith(".boxime-import-") }
            File(staged, "new-0").writeText("modified")
            assertThrows(IllegalStateException::class.java) { preview.apply(true) }
        }
        assertEquals("local", local.readText())
    }

    @Test fun restoreFailureRollsBackPriorChanges() {
        val source = tmp.newFolder()
        source.add("a.yaml", "replacement")
        source.add("b.yaml")
        source.add("dicts/词典.dict.yaml")
        val destination = tmp.newFolder()
        val old = destination.add("a.yaml", "original")
        SchemeBackup.open(destination, export(source, 3).inputStream()).use { preview ->
            val conflict = destination.add("dicts", "unrelated")
            assertThrows(IllegalStateException::class.java) { preview.apply(true) }
            assertEquals("unrelated", conflict.readText())
        }
        assertEquals("original", old.readText())
        assertFalse(File(destination, "b.yaml").exists())
    }

    @Test fun backupCannotBypassPreviewViaOrdinaryImport() {
        val root = tmp.newFolder()
        root.add("a.yaml")
        val zip = export(root, 1)
        val dest = tmp.newFolder()
        SchemeImport(dest, { true }).use { batch ->
            assertThrows(IllegalArgumentException::class.java) {
                batch.document("backup.zip", zip.inputStream())
            }
        }
        assertTrue(dest.list()!!.isEmpty())
    }
}
