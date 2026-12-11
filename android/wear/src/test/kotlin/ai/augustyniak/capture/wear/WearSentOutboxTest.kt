package ai.augustyniak.capture.wear

import ai.augustyniak.capture.io.DurableFile
import java.io.File
import java.util.UUID
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class WearSentOutboxTest {
    @get:Rule val folder = TemporaryFolder()

    private val day = TimeUnit.DAYS.toMillis(1)
    private val t0 = 1_800_000_000_000L

    private fun newId() = UUID.randomUUID().toString()

    private fun take(dir: File, id: String, bytes: Int = 100) =
        File(dir, "$id.m4a").also { it.writeBytes(ByteArray(bytes) { 1 }) }

    private fun marker(dir: File, id: String) = File(dir, "$id.sent")

    @Test fun markSentWithMatchingLengthWritesTheMarker() {
        val dir = folder.newFolder("rec")
        val id = newId()
        take(dir, id, 100)

        assertTrue(WearOutbox.markSent(dir, id, 100L, t0))

        assertTrue(marker(dir, id).isFile)
        assertEquals(emptyList<File>(), WearOutbox.unsent(dir))
    }

    @Test fun markSentWithAnotherLengthIsIgnored() {
        val dir = folder.newFolder("rec")
        val id = newId()
        val m4a = take(dir, id, 100)

        assertFalse(WearOutbox.markSent(dir, id, 99L, t0))

        assertFalse(marker(dir, id).exists())
        assertEquals(listOf(m4a), WearOutbox.unsent(dir))
    }

    @Test fun markSentForAnUnknownIdIsIgnored() {
        val dir = folder.newFolder("rec")
        val id = newId()

        assertFalse(WearOutbox.markSent(dir, id, 100L, t0))

        assertFalse(marker(dir, id).exists())
    }

    @Test fun corruptOrEmptyMarkerCountsAsUnsentAndIsNeverPruned() {
        val dir = folder.newFolder("rec")
        val corrupt = newId()
        val empty = newId()
        val corruptTake = take(dir, corrupt)
        val emptyTake = take(dir, empty)
        marker(dir, corrupt).writeText("not a marker")
        marker(dir, empty).writeBytes(ByteArray(0))

        assertEquals(setOf(corruptTake, emptyTake), WearOutbox.unsent(dir).toSet())
        WearOutbox.prune(dir, t0 + 365 * day)

        assertTrue(corruptTake.exists())
        assertTrue(emptyTake.exists())
        assertTrue(marker(dir, corrupt).exists())
        assertTrue(marker(dir, empty).exists())
    }

    @Test fun unsentExcludesSentPendingAndNonUuidNames() {
        val dir = folder.newFolder("rec")
        val sent = newId()
        val open = newId()
        take(dir, sent)
        val openTake = take(dir, open)
        WearOutbox.markSent(dir, sent, 100L, t0)
        File(dir, "${newId()}.pending").writeBytes(ByteArray(10))
        File(dir, "notes.m4a").writeBytes(ByteArray(10))
        File(dir, "${newId().uppercase()}.m4a").writeBytes(ByteArray(10))

        assertEquals(listOf(openTake), WearOutbox.unsent(dir))
    }

    @Test fun missingDirectoryHasNothingToSendOrPrune() {
        val dir = File(folder.root, "absent")

        assertEquals(emptyList<File>(), WearOutbox.unsent(dir))
        WearOutbox.prune(dir, t0)
    }

    @Test fun pruneRemovesTheTakeAndMarkerOnceSentSevenDays() {
        val dir = folder.newFolder("rec")
        val id = newId()
        val m4a = take(dir, id)
        WearOutbox.markSent(dir, id, 100L, t0)

        WearOutbox.prune(dir, t0 + 7 * day)

        assertFalse(m4a.exists())
        assertFalse(marker(dir, id).exists())
    }

    @Test fun pruneKeepsATakeSentLessThanSevenDaysAgo() {
        val dir = folder.newFolder("rec")
        val id = newId()
        val m4a = take(dir, id)
        WearOutbox.markSent(dir, id, 100L, t0)

        WearOutbox.prune(dir, t0 + 7 * day - 1)

        assertTrue(m4a.exists())
        assertTrue(marker(dir, id).exists())
    }

    @Test fun pruneNeverRemovesAnUnsentTakeAtThirtyDays() {
        val dir = folder.newFolder("rec")
        val id = newId()
        val m4a = take(dir, id)
        m4a.setLastModified(t0)

        WearOutbox.prune(dir, t0 + 30 * day)

        assertTrue(m4a.exists())
        assertEquals(listOf(m4a), WearOutbox.unsent(dir))
    }

    @Test fun pruneRemovesAnOrphanMarker() {
        val dir = folder.newFolder("rec")
        val id = newId()
        take(dir, id)
        WearOutbox.markSent(dir, id, 100L, t0)
        File(dir, "$id.m4a").delete()

        WearOutbox.prune(dir, t0 + day)

        assertFalse(marker(dir, id).exists())
    }

    @Test fun finalizeRecordingCallsOnSavedOnlyOnSuccess() {
        val dir = folder.newFolder("rec")
        val pending = File(dir, "x.pending").also { it.writeBytes(byteArrayOf(1, 2, 3)) }
        val target = File(dir, "x.m4a")
        val saved = mutableListOf<File>()

        val result = finalizeRecording(pending, target) { saved += it }

        assertTrue(result is DurableFile.Result.Saved)
        assertEquals(listOf(target), saved)
        assertFalse(pending.exists())
    }

    @Test fun finalizeRecordingKeepsPendingAndSkipsOnSavedOnFailure() {
        val dir = folder.newFolder("rec")
        val pending = File(dir, "y.pending").also { it.writeBytes(ByteArray(0)) }
        val target = File(dir, "y.m4a")
        val saved = mutableListOf<File>()

        val result = finalizeRecording(pending, target) { saved += it }

        assertTrue(result is DurableFile.Result.Failed)
        assertTrue(saved.isEmpty())
        assertTrue(pending.exists())
        assertFalse(target.exists())
    }
}
