package ai.augustyniak.capture.io

import java.nio.ByteBuffer
import java.util.UUID

/**
 * The watch to phone contract (#533), one definition for both ends.
 *
 * A take travels over a Data Layer channel at [audioPath]: an 8-byte big-endian
 * length header, then exactly that many audio bytes, so a cut stream is
 * detectable. The phone answers with a message at [ACK_PATH] whose payload is
 * `<id>:<length>`, the length it re-read from disk after the rename.
 */
object WireFormat {
    const val AUDIO_PATH_PREFIX = "/capture/audio/"
    const val ACK_PATH = "/capture/ack"
    const val PHONE_CAPABILITY = "capture_phone"
    const val HEADER_BYTES = 8

    private val uuid = Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")

    data class Ack(val id: String, val length: Long)

    /** Lowercase uuid, which is also what the Dart inbox drainer accepts. Blocks `../`. */
    fun isValidId(id: String): Boolean = uuid.matches(id)

    fun audioPath(id: String): String = AUDIO_PATH_PREFIX + id

    fun encodeHeader(length: Long): ByteArray = ByteBuffer.allocate(HEADER_BYTES).putLong(length).array()

    /** `null` for anything but exactly 8 bytes holding a positive length. */
    fun decodeHeader(bytes: ByteArray): Long? {
        if (bytes.size != HEADER_BYTES) return null
        return ByteBuffer.wrap(bytes).long.takeIf { it > 0 }
    }

    fun encodeAck(id: String, length: Long): ByteArray = "$id:$length".toByteArray(Charsets.UTF_8)

    fun parseAck(payload: ByteArray): Ack? {
        val parts = String(payload, Charsets.UTF_8).split(':')
        if (parts.size != 2 || !isValidId(parts[0])) return null
        val length = parts[1].toLongOrNull()?.takeIf { it > 0 } ?: return null
        return Ack(parts[0], length)
    }
}
