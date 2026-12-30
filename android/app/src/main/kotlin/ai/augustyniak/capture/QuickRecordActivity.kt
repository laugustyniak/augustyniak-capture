package ai.augustyniak.capture

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Bundle

/**
 * The door the "Record" launcher entry, the app shortcut, the Quick Settings
 * tile and the notification's Stop come through. It draws nothing: it holds the
 * command and brings [MainActivity] forward.
 *
 * Not exported; only the `.RecordAlias` in front of it is, and that one can
 * only record (see [QuickRecordIntents.command]).
 *
 * **Why not point the triggers at `MainActivity` itself.** A static shortcut is
 * started with `FLAG_ACTIVITY_CLEAR_TASK`, which would destroy a running
 * activity and the recording with it, and a launcher entry can bring a task
 * forward without delivering any intent. From here the flags are ours, so a
 * running app always receives `onNewIntent`. This activity keeps an empty task
 * affinity so that clearing its task touches nothing else.
 */
class QuickRecordActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // A recreated activity must not open the microphone a second time.
        if (savedInstanceState == null) {
            val command = QuickRecordIntents.command(
                intent.action,
                intent.component?.className == "$packageName.RecordAlias",
                intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0,
            )
            if (command != null) {
                QuickRecordIntents.hold(command)
                startActivity(mainActivityIntent(this))
            }
        }
        finish()
    }

    private fun mainActivityIntent(context: Context): Intent =
        Intent(context, MainActivity::class.java).addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_SINGLE_TOP or
                Intent.FLAG_ACTIVITY_CLEAR_TOP,
        )
}
