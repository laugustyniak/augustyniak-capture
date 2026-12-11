package ai.augustyniak.capture.wear

import ai.augustyniak.capture.io.WireFormat
import com.google.android.gms.wearable.CapabilityInfo
import com.google.android.gms.wearable.MessageEvent
import com.google.android.gms.wearable.WearableListenerService

/**
 * The phone's side of the conversation: its ack, and its coming into range.
 * Declared in the manifest, so the system starts it even while the app is closed.
 */
class AckListenerService : WearableListenerService() {
    override fun onMessageReceived(event: MessageEvent) {
        if (event.path != WireFormat.ACK_PATH) return
        val ack = WireFormat.parseAck(event.data) ?: return
        // Recorded only when the length matches the take on disk; see WearOutbox.markSent.
        if (WearOutbox.markSent(Recordings.directory(this), ack.id, ack.length, System.currentTimeMillis())) {
            OutboxEvents.bump()
            RecordingService.refreshSurfaces(this)
        }
    }

    override fun onCapabilityChanged(info: CapabilityInfo) {
        if (info.name == WireFormat.PHONE_CAPABILITY && info.nodes.isNotEmpty()) SendWorker.enqueue(this)
    }
}
