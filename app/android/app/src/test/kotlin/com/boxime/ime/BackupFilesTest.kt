package com.boxime.ime

import java.io.File
import java.io.IOException
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class BackupFilesTest {
    @get:Rule val tmp = TemporaryFolder()
    private val prefs get() = File(tmp.root, BackupFiles.SETTINGS)
    private val phrases get() = File(tmp.root, BackupFiles.PHRASES)
    private val files get() = BackupFiles(tmp.root)

    @Test fun commitAndChangeOnlySelectedFiles() {
        files.restore("a", "b") { it() }
        files.restore(null, "c") { it() }
        files.recover()
        assertEquals("a", prefs.readText())
        assertEquals("c", phrases.readText())
        assertEquals(2, tmp.root.list()!!.size)
    }

    @Test fun failedSecondWriteRestoresFirstFile() {
        prefs.writeText("a")
        phrases.mkdir()
        assertThrows(IOException::class.java) {
            files.restore("bad", "bad") { fail() }
        }
        assertEquals("a", prefs.readText())
        assertTrue(phrases.isDirectory)
    }

    @Test fun stalePreviewDoesNotChangeEitherFile() {
        phrases.writeText("a")
        assertThrows(IllegalStateException::class.java) {
            files.restore("bad", "bad") { error("revision changed") }
        }
        assertFalse(prefs.exists())
        assertEquals("a", phrases.readText())
    }

    @Test fun interruptedRestoreIsRolledBackOnStartup() {
        prefs.writeText("a")
        // Simulate process death by skipping the exception recovery path.
        assertThrows(AssertionError::class.java) {
            files.restore("bad", "bad") { throw AssertionError() }
        }
        assertEquals("a", files.original(BackupFiles.SETTINGS)!!.readText())
        assertNull(files.original(BackupFiles.PHRASES))
        files.recover()
        files.recover()
        assertEquals("a", prefs.readText())
        assertFalse(phrases.exists())
    }

    @Test fun committedRestoreSurvivesDeathBeforeCleanup() {
        phrases.writeText("a")
        assertThrows(AssertionError::class.java) {
            files.restore("b", "c") { commit -> commit(); throw AssertionError() }
        }
        files.recover()
        assertEquals("b", prefs.readText())
        assertEquals("c", phrases.readText())
        assertEquals(2, tmp.root.list()!!.size)
    }
}
