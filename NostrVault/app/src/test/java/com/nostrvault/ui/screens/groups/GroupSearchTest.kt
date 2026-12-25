package com.nostrvault.ui.screens.groups

import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.MuteRules
import com.nostrvault.data.model.MutedThings
import com.nostrvault.data.model.PeopleSearchRank
import com.nostrvault.data.model.groups.GroupImeta
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.groups.GroupService
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Group chats in the Messages search. Made-up groups only (Apple GroupSearchTests). */
class GroupSearchTest {
    private val me = "a".repeat(64)
    private val friend = "b".repeat(64)
    private val stranger = "c".repeat(64)
    private val blockedKey = "d".repeat(64)

    private val cafe = GroupList10009.Entry(GroupRef("wss://groups.example.org", "cafe"), "Café Growers")
    private val garden = GroupList10009.Entry(GroupRef("wss://groups.example.org", "garden"), "Garden")
    private val entries = listOf(garden, cafe)

    private fun msg(id: String, text: String, sender: String = friend, media: List<GroupImeta> = emptyList(), replyTo: String? = null) =
        GroupMessage(id, sender, text, createdAt = 1, kind = 9, isFromMe = sender == me, media = media, replyTo = replyTo)

    private fun find(query: String, vararg inGarden: GroupMessage, profiles: Map<String, FeedProfile> = emptyMap(), shown: (GroupMessage) -> Boolean = { true }) =
        GroupSearch.find(query, entries, mapOf(garden.ref to GroupService.GroupState(messages = inGarden.toList())), profiles, shown)

    @Test fun `a name matches without accents or case, and comes before a message`() {
        assertEquals(listOf(GroupSearch.Hit(cafe)), find(" CAFE "))
        assertEquals(listOf("cafe", "garden"), find("cafe", msg("1", "cafe at nine")).map { it.entry.ref.groupId })
    }

    @Test fun `blank or unknown words find nothing`() {
        assertTrue(find("  ", msg("1", "hi")).isEmpty())
        assertTrue(find("zebra", msg("1", "hi")).isEmpty())
    }

    @Test fun `the newest message with the words wins`() {
        val hit = find("rutabaga", msg("1", "rutabaga soup"), msg("2", "more Rutabaga"), msg("3", "bye")).single()
        assertEquals("2", hit.message?.id)
        assertEquals("more Rutabaga", hit.excerpt)
    }

    @Test fun `a hidden message is never found, an older shown one still is`() {
        val all = arrayOf(msg("1", "rutabaga soup"), msg("2", "rutabaga coin"))
        assertEquals("1", find("rutabaga", *all) { it.id != "2" }.single().message?.id)
        assertTrue(find("rutabaga", *all) { false }.isEmpty())
    }

    @Test fun `a photo link is not searched, its words are`() {
        val url = "https://media.example.org/" + "face".repeat(16)
        val m = msg("1", "look at this\n$url", media = listOf(GroupImeta(url, isVideo = false)))
        assertTrue(find("face", m).isEmpty())
        assertEquals("look at this", find("look", m).single().excerpt)
    }

    @Test fun `only your web and your own accounts are searched`() {
        fun shown(m: GroupMessage, mutes: MuteRules = MuteRules.NONE) = GroupSearch.isShown(m, setOf(friend), setOf(blockedKey), setOf(me), mutes)
        assertTrue(shown(msg("1", "hi")))
        assertTrue(shown(msg("1", "hi", me)))
        assertFalse(shown(msg("1", "hi", stranger)))
        assertFalse(shown(msg("1", "hi", blockedKey)))
        // The web hasn't loaded: fails closed.
        assertFalse(GroupSearch.isShown(msg("1", "hi"), emptySet(), emptySet(), setOf(me), MuteRules.NONE))
    }

    @Test fun `muted words and threads are not found, your own messages are`() {
        val parent = "e".repeat(64)
        val mutes = MuteRules(MutedThings(words = listOf("airdrop"), threads = listOf(parent)))
        fun shown(m: GroupMessage) = GroupSearch.isShown(m, setOf(friend), emptySet(), setOf(me), mutes)
        assertFalse(shown(msg("1", "free Airdrop today")))
        assertFalse(shown(msg("1", "yes", replyTo = parent)))
        assertTrue(shown(msg("1", "free airdrop today", me)))
        assertTrue(shown(msg("1", "hello")))
    }

    @Test fun `a long message is cut to the words`() {
        fun cut(text: String, q: String) = GroupSearch.excerpt(text, PeopleSearchRank.fold(q))
        val out = cut("ﬁ é ".repeat(60) + "\nthe Rutabága is ripe", "rutabaga")
        assertTrue(out, out.startsWith("…") && out.endsWith("the Rutabága is ripe"))
        assertTrue(out, out.length < 80)
        assertEquals("soup and rutabaga", cut("soup and\nrutabaga", "rutabaga"))
    }
}
