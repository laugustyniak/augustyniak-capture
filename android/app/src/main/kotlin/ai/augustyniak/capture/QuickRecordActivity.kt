package ai.augustyniak.capture

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * The door the "Record" launcher entry, the app shortcut and the Quick Settings
 * tile come through. It draws nothing and only forwards to [MainActivity].
 *
 * **Why not point them at `MainActivity` itself.** A static shortcut is started
 * with `FLAG_ACTIVITY_CLEAR_TASK`, which would destroy a running activity and
 * the recording with it, and a launcher entry can bring a task forward without
 * delivering any intent. From here the flags are ours, so a running app always
 * receives `onNewIntent`. This activity keeps an empty task affinity so that
 * clearing its task touches nothing else.
 */
class QuickRecordActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val fromHistory = intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (savedInstanceState == null && !fromHistory) {
            // The launcher entry arrives as MAIN, which means "record".
            val action = if (intent.action == QuickRecordIntents.TOGGLE) {
                QuickRecordIntents.TOGGLE
            } else {
                QuickRecordIntents.RECORD
            }
            startActivity(mainActivityIntent(this, action))
        }
        finish()
    }

    companion object {
        /** Brings the running app forward and delivers [action] to it. */
        fun mainActivityIntent(context: android.content.Context, action: String): Intent =
            Intent(context, MainActivity::class.java)
                .setAction(action)
                .addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP,
                )
    }
}
