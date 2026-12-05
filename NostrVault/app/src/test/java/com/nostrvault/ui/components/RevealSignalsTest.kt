package com.nostrvault.ui.components

import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.snapshots.Snapshot
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.flow.take
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** V-D16: scrolling the Vault list does not rebuild its whole key list every frame. */
class RevealSignalsTest {
    @Test fun `scroll frames do not read the keys again`() = runBlocking(Dispatchers.Default) {
        val offset = mutableIntStateOf(200)
        val rows = mutableStateOf(List(500) { "r$it" })
        var keyReads = 0
        val seen = mutableListOf<Pair<List<Any>, Boolean>>()
        val job = launch {
            revealSignals(atTop = { offset.intValue < 50 }, keys = { keyReads++; rows.value }).collect { seen += it }
        }
        suspend fun settle() { repeat(20) { Snapshot.sendApplyNotifications(); yield(); kotlinx.coroutines.delay(5) } }
        settle()
        val readsAtStart = keyReads
        // 100 scroll frames, all below the top.
        repeat(100) { offset.intValue = 100 + it; settle() }
        assertTrue("keys read ${keyReads - readsAtStart} times over 100 scroll frames", keyReads - readsAtStart <= 1)
        // Reaching the top and new rows still come through.
        offset.intValue = 0; settle()
        rows.value = listOf("new") + rows.value; settle()
        job.cancel()
        assertEquals(true, seen.last().second)
        assertEquals("new", seen.last().first.first())
    }
}
