package com.boxime.ime

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class SchemeImportTest {
    @get:Rule val tmp = TemporaryFolder()

    private fun zip(vararg names: String): InputStream {
        val bytes = ByteArrayOutputStream()
        ZipOutputStream(bytes).use { output ->
            for (name in names) {
                output.putNextEntry(ZipEntry(name))
                output.write("updated".toByteArray())
                output.closeEntry()
            }
        }
        return bytes.toByteArray().inputStream()
    }

    @Test fun beforeCommitFailuresLeaveExistingFilesIntact() {
        val root = tmp.newFolder()
        val existing = File(root, "base.yaml").apply { writeText("original") }
        for ((name, input) in listOf(
            "base.yaml" to null,
            "../outside" to "new".byteInputStream(),
            "invalid.zip" to zip("base.yaml", "../outside"),
            "empty.zip" to zip(),
            "oversize.zip" to zip("base.yaml", "another.yaml"),
            "bad.bxlex" to "invalid".byteInputStream(),
        )) {
            assertThrows(Exception::class.java) {
                SchemeImport(root, { false }, 10L).use { batch ->
                    batch.document(name, input)
                    batch.install()
                }
            }
            assertEquals("original", existing.readText())
            assertEquals(1, root.listFiles()!!.size)
        }
    }

    @Test fun atomicReplacementLeavesOpenReadersOnPreviousInode() {
        val root = tmp.newFolder()
        val active = File(root, "live.bxlex").apply { writeText("previous") }
        active.inputStream().use { reader ->
            SchemeImport(root, { it.readText() == "valid" }).use { batch ->
                batch.document("live.bxlex", "valid".byteInputStream())
                batch.add("office.boxime.tsv", "words".byteInputStream())
                assertEquals(2, batch.install())
            }
            assertEquals("previous", reader.bufferedReader().readText())
        }
        assertEquals("valid", active.readText())
        assertEquals("words", File(root, "office.boxime.tsv").readText())
    }

    @Test fun failureHalfwayThroughInstallationRestoresReplacedFiles() {
        val root = tmp.newFolder()
        val file = File(root, "base.yaml").apply { writeText("old") }
        File(root, "collision").mkdir()
        assertThrows(IllegalArgumentException::class.java) {
            SchemeImport(root, { true }).use { batch ->
                batch.document("bundle.zip", zip("base.yaml", "added", "collision"))
                batch.install()
            }
        }
        assertEquals("old", file.readText())
        assertFalse(File(root, "added").exists())
    }

    @Test fun interruptedStreamDoesNotTruncateDestination() {
        val root = tmp.newFolder()
        val file = File(root, "base.yaml").apply { writeText("old") }
        val broken = object : InputStream() {
            override fun read(): Int = throw IOException()
        }
        assertThrows(IOException::class.java) {
            SchemeImport(root, { true }).use { batch -> batch.document("base.yaml", broken) }
        }
        assertEquals("old", file.readText())
    }
}
