package ai.augustyniak.capture

/**
 * The command one `MainActivity` holds until its Dart side takes it.
 *
 * The slot in [QuickRecordIntents] is process-wide and outlives the activity: a
 * command left there after Back during a cold start would open the microphone
 * on the next ordinary launch. Collected here, it dies with its activity.
 */
class QuickRecordInbox {
    private var command: String? = null

    /** Moves a waiting command out of the slot; false when there was none. */
    fun collect(): Boolean {
        val waiting = QuickRecordIntents.take() ?: return false
        command = waiting
        return true
    }

    /** Returns the collected command and forgets it. */
    fun take(): String? = command.also { command = null }
}
