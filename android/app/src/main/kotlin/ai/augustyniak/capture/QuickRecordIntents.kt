package ai.augustyniak.capture

/**
 * The quick-record triggers: their intent actions, the command each one sends
 * to Dart (`QuickRecordCommand`) and the slot it waits in. Free of Android
 * types so it is unit tested on the JVM.
 *
 * **The command travels in memory, never on an intent to `MainActivity`.** That
 * activity is exported, so an action it obeyed could be sent by any app, and a
 * foreign "stop" would lose everything said afterwards. Only
 * [QuickRecordActivity], which is not exported, fills the slot.
 */
object QuickRecordIntents {
    const val RECORD = "ai.augustyniak.capture.action.RECORD"
    const val TOGGLE = "ai.augustyniak.capture.action.TOGGLE_RECORD"
    const val STOP = "ai.augustyniak.capture.action.STOP_RECORD"

    private var pending: String? = null

    val hasPending: Boolean get() = pending != null

    fun hold(command: String) {
        pending = command
    }

    /** Returns the held command and forgets it. */
    fun take(): String? = pending.also { pending = null }

    /**
     * What an intent reaching [QuickRecordActivity] asks for. [viaAlias] is the
     * one exported way in, so it can only ever record, whatever it carries.
     * Null for an unknown action and for an intent replayed from Recents.
     */
    fun command(action: String?, viaAlias: Boolean, fromHistory: Boolean): String? {
        if (fromHistory) return null
        if (viaAlias) return "record"
        return when (action) {
            RECORD -> "record"
            TOGGLE -> "toggle"
            STOP -> "stop"
            else -> null
        }
    }

    /** The notification permission is asked for once per install. */
    fun shouldAskToNotify(sdk: Int, granted: Boolean, asked: Boolean): Boolean =
        sdk >= 33 && !granted && !asked
}
