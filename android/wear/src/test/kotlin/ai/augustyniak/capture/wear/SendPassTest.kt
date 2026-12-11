package ai.augustyniak.capture.wear

import java.io.File
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SendPassTest {
    private val a = File("a.m4a")
    private val b = File("b.m4a")
    private val c = File("c.m4a")

    @Test fun allAckedSendsEveryTakeAndReportsNoRefusals() = runBlocking {
        val seen = mutableListOf<File>()
        val result = sendPass(listOf(a, b, c)) { seen += it; SendResult.ACKED }

        assertEquals(listOf(a, b, c), seen)
        assertEquals(listOf(a, b, c), result.acked)
        assertTrue(result.refused.isEmpty())
        assertEquals(false, result.noNode)
    }

    @Test fun aRefusedTakeDoesNotBlockTheNextOne() = runBlocking {
        val seen = mutableListOf<File>()
        val result = sendPass(listOf(a, b, c)) {
            seen += it
            if (it == a) SendResult.REFUSED else SendResult.ACKED
        }

        assertEquals(listOf(a, b, c), seen)
        assertEquals(listOf(b, c), result.acked)
        assertEquals(listOf(a), result.refused)
        assertEquals(false, result.noNode)
    }

    @Test fun noNodeStopsThePassAtOnce() = runBlocking {
        val seen = mutableListOf<File>()
        val result = sendPass(listOf(a, b, c)) {
            seen += it
            if (it == b) SendResult.NO_NODE else SendResult.ACKED
        }

        assertEquals(listOf(a, b), seen)
        assertEquals(listOf(a), result.acked)
        assertEquals(true, result.noNode)
    }

    @Test fun deadlineHasAMinimumAndGrowsWithSize() {
        assertEquals(60_000L, transferDeadlineMs(1))
        assertTrue(transferDeadlineMs(500L * 1024 * 1024) > transferDeadlineMs(50L * 1024 * 1024))
    }
}
