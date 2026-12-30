package ai.augustyniak.capture

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class QuickRecordIntentsTest {
    private fun direct(action: String?) =
        QuickRecordIntents.command(action, viaAlias = false, fromHistory = false)

    @Test
    fun eachActionNamesTheCommandDartParses() {
        assertEquals("record", direct(QuickRecordIntents.RECORD))
        assertEquals("toggle", direct(QuickRecordIntents.TOGGLE))
        assertEquals("stop", direct(QuickRecordIntents.STOP))
        assertNull(direct("android.intent.action.MAIN"))
        assertNull(direct(null))
    }

    @Test
    fun theExportedAliasCanOnlyRecord() {
        for (action in listOf(QuickRecordIntents.STOP, QuickRecordIntents.TOGGLE, null)) {
            assertEquals(
                "record",
                QuickRecordIntents.command(action, viaAlias = true, fromHistory = false),
            )
        }
    }

    @Test
    fun aRelaunchFromRecentsNeverRecords() {
        assertNull(
            QuickRecordIntents.command(
                QuickRecordIntents.RECORD,
                viaAlias = true,
                fromHistory = true,
            ),
        )
    }

    @Test
    fun aHeldCommandIsTakenOnce() {
        QuickRecordIntents.hold("stop")
        assertTrue(QuickRecordIntents.hasPending)
        assertEquals("stop", QuickRecordIntents.take())
        assertNull(QuickRecordIntents.take())
        assertFalse(QuickRecordIntents.hasPending)
    }

    @Test
    fun notificationsAreAskedForOnce() {
        assertTrue(QuickRecordIntents.shouldAskToNotify(33, granted = false, asked = false))
        assertFalse(QuickRecordIntents.shouldAskToNotify(33, granted = false, asked = true))
        assertFalse(QuickRecordIntents.shouldAskToNotify(33, granted = true, asked = false))
        assertFalse(QuickRecordIntents.shouldAskToNotify(32, granted = false, asked = false))
    }
}
