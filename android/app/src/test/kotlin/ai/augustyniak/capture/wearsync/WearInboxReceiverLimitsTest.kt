package ai.augustyniak.capture.wearsync

import java.io.ByteArrayInputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.file.Files
import java.util.UUID
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class WearInboxReceiverLimitsTest {
    private lateinit var root: File
    private lateinit var inbox: File
    private val id = UUID.randomUUID().toString()

    @Before fun setUp() {
        root = Files.createTempDirectory("wear_inbox_limits").toFile()
        inbox = File(root, "inbox")
    }

    @After fun tearDown() {
        root.deleteRecursively()
    }

    private fun stream(declared: Long, body: ByteArray) =
        ByteArrayInputStream(ByteBuffer.allocate(8).putLong(declared).array() + body)

    @Test(timeout = 20_000) fun hugeDeclaredLengthIsRefusedAndLeavesNothing() {
        val outcome = WearInboxReceiver.receive(inbox, id, stream(Long.MAX_VALUE, ByteArray(100)))

        assertTrue(outcome is WearInboxReceiver.Outcome.Failed)
        assertEquals(emptyList<String>(), inbox.listFiles().orEmpty().map { it.name })
    }
}
