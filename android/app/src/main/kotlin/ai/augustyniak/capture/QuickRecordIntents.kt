package ai.augustyniak.capture

/**
 * The intent actions of the quick-record triggers, and the command each one
 * sends to Dart (`QuickRecordCommand`). Free of Android types so it is unit
 * tested on the JVM.
 */
object QuickRecordIntents {
    const val RECORD = "ai.augustyniak.capture.action.RECORD"
    const val TOGGLE = "ai.augustyniak.capture.action.TOGGLE_RECORD"
    const val STOP = "ai.augustyniak.capture.action.STOP_RECORD"

    /** Null for any other intent, and for one replayed from Recents. */
    fun command(action: String?, fromHistory: Boolean): String? {
        if (fromHistory) return null
        return when (action) {
            RECORD -> "record"
            TOGGLE -> "toggle"
            STOP -> "stop"
            else -> null
        }
    }
}
