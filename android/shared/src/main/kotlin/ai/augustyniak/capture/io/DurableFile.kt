package ai.augustyniak.capture.io

import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.nio.channels.FileChannel
import java.nio.file.StandardOpenOption

/**
 * The persist-before-confirm step shared by every Kotlin producer of a take:
 * the car app, the watch recorder and the phone's watch receiver. Free of
 * Android classes so it runs under plain JUnit, and compiled into `:app` and
 * `:wear` from one source dir (`android/shared`).
 *
 * [finalize] syncs a tmp file, renames it onto its target and re-checks the
 * length. Only a [Result.Saved] may be shown or acknowledged as saved. It never
 * deletes anything: whether an empty source or a bad target goes is the
 * caller's call.
 */
object DurableFile {
    sealed class Result {
        data class Saved(val file: File) : Result()

        data class Failed(val reason: String) : Result()
    }

    /** Best effort: some filesystems refuse to open or sync a directory. */
    fun syncDirectory(dir: File?) {
        if (dir == null) return
        try {
            FileChannel.open(dir.toPath(), StandardOpenOption.READ).use { it.force(true) }
        } catch (_: Exception) {
        }
    }

    fun finalize(tmp: File, target: File): Result {
        if (!tmp.isFile || tmp.length() == 0L) return Result.Failed("nothing was recorded")
        return try {
            FileInputStream(tmp).use { it.fd.sync() }
            if (!tmp.renameTo(target)) return Result.Failed("could not finalise recording")
            syncDirectory(target.parentFile)
            if (target.length() == 0L) Result.Failed("recording was not persisted") else Result.Saved(target)
        } catch (e: IOException) {
            Result.Failed(e.message ?: "could not finalise recording")
        }
    }
}
