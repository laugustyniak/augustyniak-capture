package ai.augustyniak.capture.wearsync

import ai.augustyniak.capture.io.DurableFile
import ai.augustyniak.capture.io.WireFormat
import java.io.File
import java.io.InputStream
import java.util.concurrent.ConcurrentHashMap

/**
 * Turns one watch stream into `<inbox>/<id>.m4a`, kept free of Android classes
 * so it runs under plain JUnit.
 *
 * The take is written to `<id>.m4a.tmp` and only a stream that delivered exactly
 * the length its header declared is synced and renamed. [Outcome.Acked] carries
 * the length re-read from disk after the rename, and it is the only outcome the
 * caller may answer with an ack: the watch deletes nothing until it hears one.
 * Any other outcome leaves no `.m4a` and no tmp (the Dart drainer never sweeps
 * an `.m4a.tmp`, and the watch still holds the source), so a cut transfer costs
 * a resend and never a half take in the queue.
 */
object WearInboxReceiver {
    sealed class Outcome {
        data class Acked(val id: String, val length: Long) : Outcome()

        data class Failed(val reason: String) : Outcome()
    }

    // A take is minutes of 64 kbps AAC; anything near this is a corrupt header.
    private const val MAX_TAKE_BYTES = 2L * 1024 * 1024 * 1024

    // Ids being received right now. A second stream for the same id would share
    // one tmp file with the first and corrupt it.
    private val inFlight = ConcurrentHashMap.newKeySet<String>()

    fun receive(inbox: File, id: String, input: InputStream): Outcome {
        if (!WireFormat.isValidId(id)) return Outcome.Failed("not a take id")
        if (!inFlight.add(id)) return Outcome.Failed("already receiving this take")
        try {
            return receiveExclusive(inbox, id, input)
        } finally {
            inFlight.remove(id)
        }
    }

    private fun receiveExclusive(inbox: File, id: String, input: InputStream): Outcome {
        val tmp = File(inbox, "$id.m4a.tmp")
        return try {
            if (!inbox.isDirectory && !inbox.mkdirs()) return Outcome.Failed("inbox directory unavailable")
            val header = ByteArray(WireFormat.HEADER_BYTES)
            if (readFully(input, header) != header.size) return Outcome.Failed("short header")
            val declared = WireFormat.decodeHeader(header) ?: return Outcome.Failed("bad header")
            if (declared > MAX_TAKE_BYTES) return Outcome.Failed("declared length $declared is over the limit")

            val target = File(inbox, "$id.m4a")
            if (target.exists()) {
                // A resend of a take already kept (the ack was lost): same length means
                // the same take, anything else is not ours to overwrite.
                return if (target.length() == declared) Outcome.Acked(id, declared) else Outcome.Failed("a different take has this id")
            }

            val written = copyAtMost(input, tmp, declared)
            if (written != declared) {
                tmp.delete()
                return Outcome.Failed("stream ended after $written of $declared bytes")
            }
            when (val result = DurableFile.finalize(tmp, target)) {
                is DurableFile.Result.Failed -> {
                    tmp.delete()
                    Outcome.Failed(result.reason)
                }
                is DurableFile.Result.Saved -> {
                    val length = target.length()
                    if (length != declared) {
                        target.delete()
                        Outcome.Failed("kept $length of $declared bytes")
                    } else {
                        Outcome.Acked(id, length)
                    }
                }
            }
        } catch (e: Exception) {
            tmp.delete()
            Outcome.Failed(e.message ?: "could not receive take")
        }
    }

    private fun readFully(input: InputStream, into: ByteArray): Int {
        var read = 0
        while (read < into.size) {
            val n = input.read(into, read, into.size - read)
            if (n < 0) break
            read += n
        }
        return read
    }

    /**
     * Copies into a fresh (truncated) [tmp] and syncs nothing: [DurableFile] does.
     * Stops one byte past [declared], so an endless or overlong stream cannot fill the disk.
     */
    private fun copyAtMost(input: InputStream, tmp: File, declared: Long): Long {
        var total = 0L
        val buffer = ByteArray(64 * 1024)
        tmp.outputStream().use { out ->
            while (total <= declared) {
                val want = minOf(buffer.size.toLong(), declared - total + 1).toInt()
                val n = input.read(buffer, 0, want)
                if (n < 0) break
                out.write(buffer, 0, n)
                total += n
            }
        }
        return total
    }
}
