package ai.augustyniak.capture.wear

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/**
 * In-process "the outbox changed" signal. [AckListenerService] bumps it when an
 * ack is recorded, [SendWorker] waits on it for its own take's ack, and the
 * queue screens re-read the directory when it moves, so a take flips to "sent"
 * without a restart. The state is the files; this only says when to look.
 */
object OutboxEvents {
    private val mutableRevision = MutableStateFlow(0L)
    val revision: StateFlow<Long> = mutableRevision.asStateFlow()

    fun bump() = mutableRevision.update { it + 1 }
}
