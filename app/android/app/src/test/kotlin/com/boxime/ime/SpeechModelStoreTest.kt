package com.boxime.ime

import java.io.File
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class SpeechModelStoreTest {
    @get:Rule val tmp = TemporaryFolder()

    @Test
    fun corruptArchiveDoesNotReplaceWorkingModelOrTouchManualFiles() {
        val root = tmp.newFolder("managed")
        val manual = tmp.newFile("manual")
        val store = SpeechModelStore(root)
        val original = File(store.current().also { it.mkdir() }, "tokens.txt")
        original.writeText("installed")
        assertThrows(InvalidSpeechModel::class.java) {
            store.install("invalid".byteInputStream()) {}
        }
        assertEquals("installed", original.readText())
        assertEquals(listOf("active"), root.list()?.toList())
        store.delete()
        assertFalse(original.exists())
        assertTrue(manual.exists())
    }

    @Test
    fun interruptedPublishRestoresPreviousVersion() {
        val root = tmp.newFolder()
        File(root, "previous").mkdir()
        File(root, "previous/old").createNewFile()
        val store = SpeechModelStore(root)
        assertTrue(File(store.current(), "old").isFile)
    }

    @Test
    fun installOfficialModelWhenAvailable() {
        val archive = System.getenv("BOXIME_SPEECH_ARCHIVE")
        assumeTrue(!archive.isNullOrEmpty())
        val store = SpeechModelStore(tmp.newFolder())
        var progress = 0.0
        File(checkNotNull(archive)).inputStream().use { input ->
            store.install(input) {
                assertTrue(it in progress..1.0)
                progress = it
            }
        }
        assertEquals(1.0, progress, 0.0)
        val installed = checkNotNull(store.current().listFiles())
        assertEquals(SpeechModelStore.FILES, installed.map { it.name }.toSet())
        assertEquals(198_270_793L, installed.sumOf { it.length() })
    }
}
