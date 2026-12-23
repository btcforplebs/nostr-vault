package com.nostrvault.ui.theme

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** One running move per object; a new one replaces the old. */
class MotionStageTest {
    private val scope = CoroutineScope(Dispatchers.Unconfined + Job())
    private val stage = MotionStage()
    private val log = mutableListOf<String>()

    private fun start(target: Any, name: String) = stage.run(target, scope, onSettled = { log += "$name settled" }) {
        log += "$name on"
        try { awaitCancellation() } finally { log += "$name off" }
    }

    @Test fun `a new move stops the old one first, and only the last one settles`() {
        val a = start("list", "a")
        val b = start("list", "b")
        assertFalse(a.isActive)
        assertTrue(b.isActive)
        assertEquals(listOf("a on", "a off", "b on"), log)
        b.cancel()
        assertEquals(listOf("a on", "a off", "b on", "b off", "b settled"), log)
        assertFalse(stage.isMoving("list"))
    }

    @Test fun `moves of other objects run on`() {
        val a = start("list", "a")
        start("bars", "b")
        assertTrue(a.isActive)
        assertTrue(stage.isMoving("list") && stage.isMoving("bars"))
    }

    @Test fun `a move that finishes settles once and is off the books`() {
        stage.run("list", scope, onSettled = { log += "settled" }) { log += "on" }
        assertEquals(listOf("on", "settled"), log)
        assertFalse(stage.isMoving("list"))
    }

    @Test fun `the screen going away settles it, also when it never started`() {
        start("list", "a")
        scope.cancel()
        assertEquals(listOf("a on", "a off", "a settled"), log)
        start("list", "b")
        assertEquals("b settled", log.last())
        assertFalse(stage.isMoving("list"))
    }

    @Test fun `a change during a move waits for its end, and the newest one shows`() {
        val hold = MotionHold<List<Int>>()
        val old = listOf(1)
        val newest = listOf(3)
        assertSame(old, hold.show(old) { true })
        assertSame(old, hold.show(listOf(2)) { true })
        assertSame(old, hold.show(newest) { true })
        assertSame(newest, hold.show(newest) { false })
    }

    @Test fun `with nothing to hold back, the move is not even asked about`() {
        val hold = MotionHold<List<Int>>()
        val rows = listOf(1)
        repeat(2) { assertSame(rows, hold.show(rows) { error("read") }) }
    }
}
