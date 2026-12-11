package ai.augustyniak.capture.car

import ai.augustyniak.capture.io.DurableFile
import java.io.File
import java.util.UUID

/**
 * File naming and the persist-before-confirm step for the car app, kept free of
 * Android classes so it runs under plain JUnit.
 *
 * A recording is written to `<uuid>.m4a.tmp`; [finalize] syncs it, renames it to
 * `<uuid>.m4a` and verifies it is not empty. Only a [Result.Saved] may be shown
 * to the driver as "Saved". The uuid becomes the Recording id on the Dart side.
 */
object CarCaptureFiles {
    sealed class Result {
        data class Saved(val file: File) : Result()

        data class Failed(val reason: String) : Result()
    }

    /** Lowercase v4 uuid, accepted by the Dart inbox drainer. */
    fun newId(): String = UUID.randomUUID().toString()

    fun tmpFile(inbox: File, id: String): File = File(inbox, "$id.m4a.tmp")

    /**
     * [samples] is the number of PCM samples that went into [tmp]. Zero means the
     * host closed the microphone at once: the muxer may still have written a
     * valid, empty MP4, and "Saved" would be a lie. There is no audio to lose, so
     * that is the one case where the file is deleted.
     */
    fun finalize(tmp: File, samples: Long): Result {
        if (samples == 0L) {
            tmp.delete()
            return Result.Failed("nothing was recorded")
        }
        if (!tmp.isFile || tmp.length() == 0L) {
            // An empty tmp carries nothing to keep; a missing one is already gone.
            if (tmp.isFile) tmp.delete()
            return Result.Failed("nothing was recorded")
        }
        val target = File(tmp.parentFile, tmp.name.removeSuffix(".tmp"))
        return when (val result = DurableFile.finalize(tmp, target)) {
            is DurableFile.Result.Saved -> Result.Saved(result.file)
            is DurableFile.Result.Failed -> {
                // An empty target is a rename that persisted nothing; there is no audio to lose.
                if (target.isFile && target.length() == 0L) target.delete()
                Result.Failed(result.reason)
            }
        }
    }
}
