package com.boxime.ime

import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class ModelPackagesTest {
    @get:Rule val tmp = TemporaryFolder()
    private fun item(text: String, name: String = "daily.bxlm") =
        name to { text.byteInputStream() }

    @Test fun replaceRollbackAndUninstallLeaveLegacyFilesAlone() {
        val legacy = tmp.newFile("daily.bxlm")
        val root = tmp.newFolder("models")
        val store = ModelPackages(root)
        for (data in listOf("one", "two", "three")) {
            store.install(listOf(item(data))) { true }
        }
        assertEquals(8L, store.status()["managedBytes"])
        val reopened = ModelPackages(root)
        assertThrows(IllegalStateException::class.java) { reopened.rollback { false } }
        assertEquals("three", File(reopened.current(), "daily.bxlm").readText())
        reopened.rollback { true }
        assertEquals("two", File(reopened.current(), "daily.bxlm").readText())
        reopened.uninstall()
        assertNull(reopened.current())
        assertTrue(legacy.isFile)
        assertFalse(root.listFiles()!!.any { it.isDirectory })
    }

    @Test fun invalidOrInterruptedCopyNeverPublishes() {
        val store = ModelPackages(tmp.newFolder())
        store.install(listOf(item("one"))) { true }
        val original = store.current()
        assertThrows(IllegalStateException::class.java) { store.install(listOf(item("bad"))) { false } }
        assertThrows(IllegalArgumentException::class.java) {
            store.install(listOf(item("bad","../daily.bxlm"))) { true }
        }
        assertThrows(IllegalArgumentException::class.java) {
            store.install(listOf(item("a"), item("b"))) { true }
        }
        assertThrows(IllegalStateException::class.java) {
            store.install(listOf("daily.bxlm" to { error("closed") })) { true }
        }
        assertEquals(original, store.current())
        assertEquals("one", File(original, "daily.bxlm").readText())
    }
}
