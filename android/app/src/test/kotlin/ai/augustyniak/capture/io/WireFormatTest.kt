package ai.augustyniak.capture.io

import java.nio.ByteBuffer
import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

// Lives under :app for now; see DurableFileTest.
class WireFormatTest {
    private val id = UUID.randomUUID().toString()

    @Test
    fun pathsAndCapabilityAreTheContract() {
        assertEquals("/capture/audio/", WireFormat.AUDIO_PATH_PREFIX)
        assertEquals("/capture/ack", WireFormat.ACK_PATH)
        assertEquals("capture_phone", WireFormat.PHONE_CAPABILITY)
        assertEquals("/capture/audio/$id", WireFormat.audioPath(id))
    }

    @Test
    fun headerIsEightBytesBigEndian() {
        val header = WireFormat.encodeHeader(0x0102030405L)

        assertEquals(8, header.size)
        assertEquals(0x0102030405L, ByteBuffer.wrap(header).long)
    }

    @Test
    fun headerRoundTrips() {
        assertEquals(123_456_789L, WireFormat.decodeHeader(WireFormat.encodeHeader(123_456_789L)))
    }

    @Test
    fun headerThatIsShortLongZeroOrNegativeIsRejected() {
        assertNull(WireFormat.decodeHeader(ByteArray(3)))
        assertNull(WireFormat.decodeHeader(ByteArray(9)))
        assertNull(WireFormat.decodeHeader(ByteBuffer.allocate(8).putLong(0).array()))
        assertNull(WireFormat.decodeHeader(ByteBuffer.allocate(8).putLong(-1).array()))
    }

    @Test
    fun ackRoundTrips() {
        val ack = WireFormat.parseAck(WireFormat.encodeAck(id, 4242L))

        assertEquals(WireFormat.Ack(id, 4242L), ack)
    }

    @Test
    fun ackPayloadIsIdColonLength() {
        assertEquals("$id:4242", String(WireFormat.encodeAck(id, 4242L), Charsets.UTF_8))
    }

    @Test
    fun garbageAndNegativeAcksAreRejected() {
        for (payload in listOf("", "garbage", "$id:", "$id:abc", "$id:-5", "$id:0", ":5", "../evil:5", "${id.uppercase()}:5", "$id:5:6")) {
            assertNull(payload, WireFormat.parseAck(payload.toByteArray(Charsets.UTF_8)))
        }
    }

    @Test
    fun idMustBeALowercaseUuid() {
        repeat(20) { assertTrue(WireFormat.isValidId(UUID.randomUUID().toString())) }
        assertFalse(WireFormat.isValidId(id.uppercase()))
        assertFalse(WireFormat.isValidId("../evil"))
        assertFalse(WireFormat.isValidId("$id/../x"))
        assertFalse(WireFormat.isValidId(""))
    }
}
