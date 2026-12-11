package ai.augustyniak.capture.wear

import java.io.File

/** What one send attempt of a single take came to. */
enum class SendResult {
    /** The phone acknowledged this exact take. */
    ACKED,

    /** The phone is there but did not acknowledge this take (refused, or no ack in time). */
    REFUSED,

    /** The phone node is gone (channel open or stream failed): no later take can go either. */
    NO_NODE,
}

class PassResult(val acked: List<File>, val refused: List<File>, val noNode: Boolean)

/**
 * One pass over [takes]: a refused take is skipped so it never blocks the ones
 * behind it, and the pass stops only when the phone node is gone.
 */
suspend fun sendPass(takes: List<File>, send: suspend (File) -> SendResult): PassResult {
    val acked = mutableListOf<File>()
    val refused = mutableListOf<File>()
    for (take in takes) {
        when (send(take)) {
            SendResult.ACKED -> acked += take
            SendResult.REFUSED -> refused += take
            SendResult.NO_NODE -> return PassResult(acked, refused, noNode = true)
        }
    }
    return PassResult(acked, refused, noNode = false)
}

/** Size-proportional ceiling for one transfer: at least a minute, then 16 KiB/s. */
fun transferDeadlineMs(length: Long): Long = maxOf(60_000L, length * 1000 / (16 * 1024))
