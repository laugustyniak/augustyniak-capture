package ai.augustyniak.capture.io

import java.io.File
import java.nio.file.Files
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

// Lives under :app for now; the shared source dir (android/shared) is wired into
// both modules' test source sets when the implementation lands, so :wear runs it too.
class DurableFileTest {
    private lateinit var dir: File

    @Before
    fun setUp() {
        dir = Files.createTempDirectory("durable").toFile()
    }

    @After
    fun tearDown() {
        dir.deleteRecursively()
    }

    @Test
    fun renamesTmpToTargetAndReportsSaved() {
        val tmp = File(dir, "a.m4a.tmp").also { it.writeBytes(byteArrayOf(1, 2, 3)) }
        val target = File(dir, "a.m4a")

        val result = DurableFile.finalize(tmp, target)

        assertTrue(result is DurableFile.Result.Saved)
        assertEquals(target, (result as DurableFile.Result.Saved).file)
        assertFalse(tmp.exists())
        assertArrayEquals(byteArrayOf(1, 2, 3), target.readBytes())
    }

    @Test
    fun emptyTmpFailsAndLeavesNoTarget() {
        val tmp = File(dir, "b.m4a.tmp").also { it.writeBytes(ByteArray(0)) }
        val target = File(dir, "b.m4a")

        val result = DurableFile.finalize(tmp, target)

        assertTrue(result is DurableFile.Result.Failed)
        assertFalse(target.exists())
        // finalize never deletes: whether an empty source goes is the caller's call.
        assertTrue(tmp.exists())
    }

    @Test
    fun missingTmpFailsAndLeavesNoTarget() {
        val target = File(dir, "c.m4a")

        val result = DurableFile.finalize(File(dir, "c.m4a.tmp"), target)

        assertTrue(result is DurableFile.Result.Failed)
        assertFalse(target.exists())
    }
}
