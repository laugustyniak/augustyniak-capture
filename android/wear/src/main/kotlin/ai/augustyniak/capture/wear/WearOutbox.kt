package ai.augustyniak.capture.wear

import ai.augustyniak.capture.io.DurableFile
import ai.augustyniak.capture.io.WireFormat
import java.io.File
import java.util.concurrent.TimeUnit

/**
 * Which takes in `files/recordings/` the phone has confirmed (#533), kept free of
 * Android classes so it runs under plain JUnit.
 *
 * A take is `<uuid>.m4a`. The phone's ack, once it matches the length on disk,
 * becomes a `<uuid>.sent` marker holding `<length> <ackedAtMillis>`. A take with
 * no valid marker is unsent, so a corrupt marker costs a resend and never the
 * take. Only a sent take is ever deleted, and only [RETENTION_MS] after its ack:
 * the watch's copy is the safety net until then.
 */
object WearOutbox {
    val RETENTION_MS: Long = TimeUnit.DAYS.toMillis(7)

    private const val MARKER = ".sent"

    private fun idOf(file: File): String? =
        file.name.removeSuffix(".m4a").takeIf { file.name.endsWith(".m4a") && WireFormat.isValidId(it) }

    private fun markerFile(dir: File, id: String) = File(dir, "$id$MARKER")

    /** `null` for a missing, empty or malformed marker. */
    private fun readMarker(marker: File): Pair<Long, Long>? = try {
        val parts = marker.readText().trim().split(' ')
        val length = parts.getOrNull(0)?.toLongOrNull()
        val ackedAt = parts.getOrNull(1)?.toLongOrNull()
        if (parts.size == 2 && length != null && length > 0 && ackedAt != null && ackedAt > 0) length to ackedAt else null
    } catch (_: Exception) {
        null
    }

    /** `true` only for a valid marker whose length still equals the take's. */
    fun isSent(dir: File, id: String): Boolean {
        val take = File(dir, "$id.m4a")
        val marker = readMarker(markerFile(dir, id)) ?: return false
        return take.isFile && take.length() == marker.first
    }

    /** Oldest first, so a backlog goes out in the order it was recorded. */
    fun unsent(dir: File): List<File> =
        dir.listFiles().orEmpty()
            .filter { it.isFile && idOf(it)?.let { id -> !isSent(dir, id) } == true }
            .sortedBy { it.lastModified() }

    /** Records an ack. Ignored unless the take exists with exactly the acknowledged length. */
    fun markSent(dir: File, id: String, ackLength: Long, now: Long): Boolean {
        if (!WireFormat.isValidId(id) || ackLength <= 0 || now <= 0) return false
        val take = File(dir, "$id.m4a")
        if (!take.isFile || take.length() != ackLength) return false
        return try {
            val tmp = File(dir, "$id$MARKER.tmp")
            tmp.writeText("$ackLength $now")
            DurableFile.finalize(tmp, markerFile(dir, id)) is DurableFile.Result.Saved
        } catch (_: Exception) {
            false
        }
    }

    /**
     * Deletes takes sent [RETENTION_MS] ago or more, markers whose take is gone,
     * and `.sent.tmp` files. Most are left over from a failed write, but an ack
     * landing on the listener thread can race a prune and lose its tmp; that
     * [markSent] then returns false, the take stays unsent and is sent again,
     * which the phone answers idempotently.
     */
    fun prune(dir: File, now: Long) {
        for (file in dir.listFiles().orEmpty()) {
            if (file.isFile && file.name.endsWith("$MARKER.tmp")) {
                file.delete()
                continue
            }
            if (!file.isFile || !file.name.endsWith(MARKER)) continue
            val id = file.name.removeSuffix(MARKER)
            if (!WireFormat.isValidId(id)) continue
            val take = File(dir, "$id.m4a")
            if (!take.exists()) {
                file.delete()
                continue
            }
            val marker = readMarker(file) ?: continue
            if (take.length() == marker.first && now - marker.second >= RETENTION_MS) {
                // The take first: a marker without a take is cleaned up, a take
                // without its marker would be sent again.
                if (take.delete()) file.delete()
            }
        }
    }
}

/**
 * Persist before anything else: syncs [pending], renames it onto [target] and
 * only then calls [onSaved]. A failure keeps [pending] for the queue's
 * "unfinished" row and never calls it.
 */
fun finalizeRecording(pending: File, target: File, onSaved: (File) -> Unit): DurableFile.Result {
    val result = DurableFile.finalize(pending, target)
    if (result is DurableFile.Result.Saved) onSaved(result.file)
    return result
}
