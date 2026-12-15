package com.nostrvault.service.groups

import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.ui.components.liveCountText
import org.junit.Assert.assertEquals
import org.junit.Test

class GroupLiveTest {
    private val a = GroupRef("wss://gang.example", "aaa")
    private val b = GroupRef("wss://gang.example", "bbb")
    private val notJoined = GroupRef("wss://gang.example", "ccc")
    private val p1 = "1".repeat(64)
    private val p2 = "2".repeat(64)

    @Test fun `a joined group is live only while its 39004 lists someone`() {
        val entries = listOf(GroupList10009.Entry(a, null), GroupList10009.Entry(b, null))
        val states = mapOf(
            a to GroupService.GroupState(live = listOf(p1, p2)),
            b to GroupService.GroupState(live = emptyList()), // the room emptied
            notJoined to GroupService.GroupState(live = listOf(p1)), // a preview, not ours
        )
        assertEquals(setOf(a), GroupLive.liveRefs(entries, states))
    }

    @Test fun `no 39004 yet is not live`() {
        assertEquals(emptySet<GroupRef>(), GroupLive.liveRefs(listOf(GroupList10009.Entry(a, null)), mapOf(a to GroupService.GroupState())))
        assertEquals(0, GroupLive.count(null))
    }

    @Test fun `row pill reads Live dot count`() {
        assertEquals(2, GroupLive.count(GroupService.GroupState(live = listOf(p1, p2))))
        assertEquals("Live · 2", liveCountText(2))
    }
}
