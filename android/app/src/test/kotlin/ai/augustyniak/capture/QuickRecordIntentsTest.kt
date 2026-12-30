package ai.augustyniak.capture

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class QuickRecordIntentsTest {
    @Test
    fun eachActionNamesTheCommandDartParses() {
        assertEquals("record", QuickRecordIntents.command(QuickRecordIntents.RECORD, false))
        assertEquals("toggle", QuickRecordIntents.command(QuickRecordIntents.TOGGLE, false))
        assertEquals("stop", QuickRecordIntents.command(QuickRecordIntents.STOP, false))
    }

    @Test
    fun aRelaunchFromRecentsNeverRecords() {
        assertNull(QuickRecordIntents.command(QuickRecordIntents.RECORD, true))
    }

    @Test
    fun anOrdinaryLaunchIsNoCommand() {
        assertNull(QuickRecordIntents.command("android.intent.action.MAIN", false))
        assertNull(QuickRecordIntents.command(null, false))
    }
}
