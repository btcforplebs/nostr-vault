package com.nostrvault.ui.screens.dashboard

import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.saveable.SaverScope
import com.nostrvault.data.model.VaultViewMode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotSame
import org.junit.Test

class VaultListStatesTest {
    private val positions = mapOf(
        VaultViewMode.NOTES to (40 to 12),
        VaultViewMode.LIKES to (3 to 0),
        VaultViewMode.ZAPS to (0 to 0),
        VaultViewMode.BOOKMARKS to (7 to 5),
        VaultViewMode.FOLLOWERS to (120 to 30),
    )

    private fun states() = VaultListStates { mode ->
        val (i, o) = positions.getValue(mode)
        LazyListState(i, o)
    }

    @Test fun `each page has its own scroll state`() {
        val s = states()
        val all = VaultViewMode.entries.map { s[it] }
        for (a in all.indices) for (b in all.indices) if (a != b) assertNotSame(all[a], all[b])
    }

    @Test fun `switching pages finds each page where it was left`() {
        val s = states()
        for ((mode, pos) in positions) {
            assertEquals("$mode index", pos.first, s[mode].firstVisibleItemIndex)
            assertEquals("$mode offset", pos.second, s[mode].firstVisibleItemScrollOffset)
        }
    }

    @Test fun `every page's place survives save and restore`() {
        @Suppress("UNCHECKED_CAST")
        val saver = VaultListStates.Saver as androidx.compose.runtime.saveable.Saver<VaultListStates, Any>
        val saved = with(saver) { SaverScope { true }.save(states()) }!!
        val back = saver.restore(saved)!!
        for ((mode, pos) in positions) {
            assertEquals("$mode index", pos.first, back[mode].firstVisibleItemIndex)
            assertEquals("$mode offset", pos.second, back[mode].firstVisibleItemScrollOffset)
        }
    }
}
