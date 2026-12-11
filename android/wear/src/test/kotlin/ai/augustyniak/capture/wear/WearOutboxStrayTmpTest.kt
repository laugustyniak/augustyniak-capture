package ai.augustyniak.capture.wear

import java.io.File
import java.util.UUID
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class WearOutboxStrayTmpTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun pruneRemovesAStraySentTmpAndKeepsTheTake() {
        val dir = folder.newFolder("rec")
        val id = UUID.randomUUID().toString()
        val take = File(dir, "$id.m4a").also { it.writeBytes(ByteArray(10) { 1 }) }
        val stray = File(dir, "$id.sent.tmp").also { it.writeText("10 1800000000000") }

        WearOutbox.prune(dir, 1_800_000_000_000L)

        assertFalse(stray.exists())
        assertTrue(take.exists())
    }
}
