package ai.augustyniak.capture.wear

import ai.augustyniak.capture.io.WireFormat
import android.content.Context
import android.util.Log
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.google.android.gms.tasks.Tasks
import com.google.android.gms.wearable.CapabilityClient
import com.google.android.gms.wearable.ChannelClient
import com.google.android.gms.wearable.Node
import com.google.android.gms.wearable.Wearable
import java.io.File
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Sends every take the phone has not acknowledged (#533).
 *
 * It never returns `retry` or `failure`: a take that could not go stays unsent on
 * disk, and the next trigger (a new take, the app opening, the phone coming in
 * range, the 15-minute sweep) simply runs it again. So WorkManager's backoff
 * never decides when a recording leaves the wrist, and no error here can touch
 * the recording, which is already on disk and is deleted by nothing but the
 * seven-day prune of a *sent* take.
 *
 * Resending is safe: the phone acknowledges a take it already holds without
 * rewriting it.
 */
class SendWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        try {
            withContext(Dispatchers.IO) { sendAll() }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            Log.w(TAG, "send pass failed", e)
        }
        return Result.success()
    }

    private suspend fun sendAll() {
        val dir = Recordings.directory(applicationContext)
        WearOutbox.prune(dir, System.currentTimeMillis())
        OutboxEvents.bump()
        val node = phoneNode() ?: return
        // A take the phone refused is not retried in this pass; the next trigger does.
        val refused = mutableSetOf<File>()
        // A take recorded while this runs is covered by the work its finalize
        // appended; the rescan covers one that landed between listing and finishing.
        while (true) {
            val pending = WearOutbox.unsent(dir).filter { it !in refused }
            val result = sendPass(pending) { send(node, it, dir) }
            refused += result.refused
            if (result.noNode || result.acked.isEmpty()) return
        }
    }

    /** Nearest reachable phone that advertises `capture_phone`, or `null`. */
    private fun phoneNode(): Node? {
        val info = Tasks.await(
            Wearable.getCapabilityClient(applicationContext)
                .getCapability(WireFormat.PHONE_CAPABILITY, CapabilityClient.FILTER_REACHABLE),
            CALL_TIMEOUT_S,
            TimeUnit.SECONDS,
        )
        return info.nodes.firstOrNull { it.isNearby } ?: info.nodes.firstOrNull()
    }

    private suspend fun send(node: Node, take: File, dir: File): SendResult {
        val id = take.nameWithoutExtension
        val client = Wearable.getChannelClient(applicationContext)
        val channel = try {
            Tasks.await(client.openChannel(node.id, WireFormat.audioPath(id)), CALL_TIMEOUT_S, TimeUnit.SECONDS)
        } catch (e: Exception) {
            Log.w(TAG, "could not open a channel", e)
            return SendResult.NO_NODE
        }
        try {
            val length = take.length()
            try {
                // The write is blocking and a stalled link never errors by itself,
                // so a watchdog closes the channel once the deadline passes, which
                // fails the write.
                coroutineScope {
                    val watchdog = launch {
                        delay(transferDeadlineMs(length))
                        closeQuietly(client, channel)
                    }
                    try {
                        Tasks.await(client.getOutputStream(channel), CALL_TIMEOUT_S, TimeUnit.SECONDS).use { out ->
                            out.write(WireFormat.encodeHeader(length))
                            take.inputStream().use { it.copyTo(out) }
                        }
                    } finally {
                        watchdog.cancel()
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.w(TAG, "transfer failed", e)
                return SendResult.NO_NODE
            }
            // The stream is closed, so the phone sees EOF; now wait for its verdict.
            val acked = withTimeoutOrNull(ACK_TIMEOUT_MS) {
                OutboxEvents.revision.first { WearOutbox.isSent(dir, id) }
                true
            } ?: false
            return if (acked) SendResult.ACKED else SendResult.REFUSED
        } finally {
            closeQuietly(client, channel)
        }
    }

    private fun closeQuietly(client: ChannelClient, channel: ChannelClient.Channel) {
        try {
            Tasks.await(client.close(channel), CALL_TIMEOUT_S, TimeUnit.SECONDS)
        } catch (_: Exception) {
        }
    }

    companion object {
        private const val TAG = "SendWorker"
        private const val ONE_TIME = "send-takes"
        private const val PERIODIC = "send-takes-periodic"
        private const val ACK_TIMEOUT_MS = 30_000L
        private const val CALL_TIMEOUT_S = 15L

        /**
         * Runs a send pass soon. Unique work with APPEND_OR_REPLACE: a pass already
         * running finishes first and the new one follows it, so a trigger that
         * arrives mid-send is never dropped; this worker never fails, so the chain
         * is never replaced.
         */
        fun enqueue(context: Context) {
            try {
                WorkManager.getInstance(context).enqueueUniqueWork(
                    ONE_TIME,
                    ExistingWorkPolicy.APPEND_OR_REPLACE,
                    OneTimeWorkRequestBuilder<SendWorker>().build(),
                )
            } catch (e: Exception) {
                Log.w(TAG, "could not schedule a send pass", e)
            }
        }

        /** The sweep for lost acks and the seven-day prune while the app stays closed. */
        fun schedulePeriodic(context: Context) {
            try {
                WorkManager.getInstance(context).enqueueUniquePeriodicWork(
                    PERIODIC,
                    ExistingPeriodicWorkPolicy.KEEP,
                    PeriodicWorkRequestBuilder<SendWorker>(15, TimeUnit.MINUTES).build(),
                )
            } catch (e: Exception) {
                Log.w(TAG, "could not schedule the periodic sweep", e)
            }
        }
    }
}
