package ai.augustyniak.capture.wearsync

import ai.augustyniak.capture.io.WireFormat
import android.util.Log
import com.google.android.gms.tasks.Tasks
import com.google.android.gms.wearable.ChannelClient
import com.google.android.gms.wearable.Wearable
import com.google.android.gms.wearable.WearableListenerService
import java.io.File

/**
 * Receives a take from the watch (#533) into the same `<filesDir>/inbox` the car
 * app and the Assistant note write to; the Dart side drains it when the app is
 * opened. Thin glue: everything that decides whether the take is kept lives in
 * [WearInboxReceiver].
 *
 * The system starts this service for a channel opened by the paired watch, even
 * with the app closed, and it never starts a Flutter engine: the take waits in
 * the inbox like any other external capture. The ack goes out only for a take
 * that is durably on disk, and the channel is closed whatever happened.
 * Callbacks arrive on a background thread, so blocking on a task is fine here.
 */
class WearReceiverService : WearableListenerService() {
    override fun onChannelOpened(channel: ChannelClient.Channel) {
        if (!channel.path.startsWith(WireFormat.AUDIO_PATH_PREFIX)) return
        val id = channel.path.removePrefix(WireFormat.AUDIO_PATH_PREFIX)
        val channels = Wearable.getChannelClient(this)
        try {
            val outcome = Tasks.await(channels.getInputStream(channel)).use {
                WearInboxReceiver.receive(File(filesDir, "inbox"), id, it)
            }
            when (outcome) {
                is WearInboxReceiver.Outcome.Acked -> Tasks.await(
                    Wearable.getMessageClient(this).sendMessage(
                        channel.nodeId,
                        WireFormat.ACK_PATH,
                        WireFormat.encodeAck(outcome.id, outcome.length),
                    ),
                )
                is WearInboxReceiver.Outcome.Failed -> Log.w(TAG, "take $id refused: ${outcome.reason}")
            }
        } catch (e: Exception) {
            Log.w(TAG, "take $id not received", e)
        } finally {
            try {
                Tasks.await(channels.close(channel))
            } catch (_: Exception) {
            }
        }
    }

    private companion object {
        const val TAG = "WearReceiver"
    }
}
