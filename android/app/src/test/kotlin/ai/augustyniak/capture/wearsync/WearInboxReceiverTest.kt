package ai.augustyniak.capture.wearsync

import java.io.ByteArrayInputStream
import java.io.File
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.file.Files
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class WearInboxReceiverTest {
    private lateinit var root: File
    private lateinit var inbox: File
    private val id = UUID.randomUUID().toString()
    private val audio = ByteArray(1000) { (it % 251).toByte() }

    @Before
    fun setUp() {
        root = Files.createTempDirectory("wear_inbox").toFile()
        inbox = File(root, "inbox")
    }

    @After
    fun tearDown() {
        root.deleteRecursively()
    }

    private fun header(length: Long) = ByteBuffer.allocate(8).putLong(length).array()

    private fun stream(declared: Long, body: ByteArray) = ByteArrayInputStream(header(declared) + body)

    private fun names() = inbox.listFiles().orEmpty().map { it.name }.sorted()

    @Test
    fun completeStreamWritesTheTakeAndAcksTheActualLength() {
        val outcome = WearInboxReceiver.receive(inbox, id, stream(audio.size.toLong(), audio))

        assertEquals(WearInboxReceiver.Outcome.Acked(id, audio.size.toLong()), outcome)
        assertArrayEquals(audio, File(inbox, "$id.m4a").readBytes())
        assertEquals(listOf("$id.m4a"), names())
    }

    @Test
    fun inboxIsCreatedWhenMissing() {
        assertFalse(inbox.exists())

        val outcome = WearInboxReceiver.receive(inbox, id, stream(audio.size.toLong(), audio))

        assertTrue(outcome is WearInboxReceiver.Outcome.Acked)
        assertTrue(File(inbox, "$id.m4a").isFile)
    }

    @Test
    fun truncatedStreamLeavesNoM4aAndNoTmp() {
        val outcome = WearInboxReceiver.receive(inbox, id, stream(1000, audio.copyOf(400)))

        assertTrue(outcome is WearInboxReceiver.Outcome.Failed)
        assertEquals(emptyList<String>(), names())
    }

    @Test
    fun zeroNegativeOrShortHeaderIsRefused() {
        val refused = listOf(
            stream(0, audio),
            stream(-1, audio),
            ByteArrayInputStream(byteArrayOf(0, 0, 0)),
            ByteArrayInputStream(ByteArray(0)),
        )
        for (input in refused) {
            assertTrue(WearInboxReceiver.receive(inbox, id, input) is WearInboxReceiver.Outcome.Failed)
        }
        assertEquals(emptyList<String>(), names())
    }

    @Test
    fun idThatIsNotALowercaseUuidIsRefused() {
        for (bad in listOf("../evil", "..", "x", "", id.uppercase(), "$id/../x")) {
            val outcome = WearInboxReceiver.receive(inbox, bad, stream(audio.size.toLong(), audio))
            assertTrue(bad, outcome is WearInboxReceiver.Outcome.Failed)
        }
        assertEquals(emptyList<String>(), names())
        assertFalse(File(root, "evil.m4a").exists())
    }

    @Test
    fun receivingTheSameIdTwiceIsIdempotent() {
        val first = WearInboxReceiver.receive(inbox, id, stream(audio.size.toLong(), audio))
        val second = WearInboxReceiver.receive(inbox, id, stream(audio.size.toLong(), audio))

        assertEquals(first, second)
        assertTrue(second is WearInboxReceiver.Outcome.Acked)
        assertEquals(listOf("$id.m4a"), names())
    }

    @Test
    fun existingTakeOfAnotherLengthFailsAndStaysUntouched() {
        inbox.mkdirs()
        val existing = byteArrayOf(9, 9, 9, 9, 9)
        File(inbox, "$id.m4a").writeBytes(existing)

        val outcome = WearInboxReceiver.receive(inbox, id, stream(audio.size.toLong(), audio))

        assertTrue(outcome is WearInboxReceiver.Outcome.Failed)
        assertArrayEquals(existing, File(inbox, "$id.m4a").readBytes())
    }

    @Test
    fun staleTmpFromAnEarlierKillIsOverwrittenByTheNextCompleteStream() {
        inbox.mkdirs()
        File(inbox, "$id.m4a.tmp").writeBytes(ByteArray(5000) { 7 })

        val outcome = WearInboxReceiver.receive(inbox, id, stream(audio.size.toLong(), audio))

        assertEquals(WearInboxReceiver.Outcome.Acked(id, audio.size.toLong()), outcome)
        assertArrayEquals(audio, File(inbox, "$id.m4a").readBytes())
        assertEquals(listOf("$id.m4a"), names())
    }

    @Test
    fun twoConcurrentReceivesOfOneIdYieldExactlyOneAck() {
        val inFlight = CountDownLatch(1)
        val release = CountDownLatch(1)
        // Blocks on its first read, so the first receive is provably still in flight.
        val blocking = object : InputStream() {
            private val delegate = stream(audio.size.toLong(), audio)

            override fun read(): Int {
                inFlight.countDown()
                release.await(10, TimeUnit.SECONDS)
                return delegate.read()
            }

            override fun read(b: ByteArray, off: Int, len: Int): Int {
                inFlight.countDown()
                release.await(10, TimeUnit.SECONDS)
                return delegate.read(b, off, len)
            }
        }
        val pool = Executors.newSingleThreadExecutor()
        try {
            val first = pool.submit<WearInboxReceiver.Outcome> { WearInboxReceiver.receive(inbox, id, blocking) }
            assertTrue(inFlight.await(10, TimeUnit.SECONDS))

            val second = WearInboxReceiver.receive(inbox, id, stream(audio.size.toLong(), audio))
            release.countDown()

            assertTrue(second is WearInboxReceiver.Outcome.Failed)
            assertEquals(WearInboxReceiver.Outcome.Acked(id, audio.size.toLong()), first.get(10, TimeUnit.SECONDS))
            assertEquals(listOf("$id.m4a"), names())
        } finally {
            release.countDown()
            pool.shutdownNow()
        }
    }
}
