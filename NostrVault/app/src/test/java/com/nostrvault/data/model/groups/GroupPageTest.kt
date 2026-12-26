package com.nostrvault.data.model.groups

import com.nostrvault.service.groups.GroupUnread
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What a group's page shows and offers. Apple twin: GroupPageTests.swift. */
class GroupPageTest {
    private val ref = GroupRef("wss://groups.example.com", "walkers")
    private val ann = "a".repeat(64)
    private val bo = "b".repeat(64)
    private val cy = "c".repeat(64)
    private val di = "d".repeat(64)

    private fun message(n: Int, text: String, from: String = ann, mine: Boolean = false) =
        GroupMessage(n.toString().padStart(64, '0'), from, text, n.toLong(), GroupKinds.CHAT, mine)

    private fun info(vararg tags: List<String>) = GroupInfo.from(
        GroupWireEvent.of("1".repeat(64), ann, 1, 39000, listOf(listOf("d", "walkers"), listOf("name", "Walkers")) + tags, ""), ref,
    )!!

    private fun person(key: String, vararg roles: String) = GroupMember(key, roles.toList())

    @Test fun bannerIsReadOnlyOverHttpsAndKeptByAnEdit() {
        val banner = listOf("banner", "https://img.example/b.jpg")
        assertEquals("https://img.example/b.jpg", info(banner).bannerUrl)
        assertNull(info(listOf("banner", "http://img.example/b.jpg")).bannerUrl)
        assertNull(info().bannerUrl)
        assertTrue("an admin's edit sends it back", info(banner).kept.contains(banner))
    }

    @Test fun onlyAPrivateGroupYouAreNotInIsLocked() {
        assertTrue(GroupPage.isLocked(isMember = false, isPrivate = true))
        assertFalse(GroupPage.isLocked(isMember = true, isPrivate = true))
        assertFalse(GroupPage.isLocked(isMember = false, isPrivate = false))
    }

    @Test fun chatIsReadOnlyWhileTheOpenPageKnowsItIsPublic() {
        assertTrue(GroupPage.readsChat(isMember = false, isPrivate = false, open = true))
        assertFalse(GroupPage.readsChat(isMember = false, isPrivate = false, open = false))
        assertFalse(GroupPage.readsChat(isMember = false, isPrivate = true, open = true))
        assertFalse(GroupPage.readsChat(isMember = false, isPrivate = null, open = true))
    }

    @Test fun joinForAnOpenGroupAndACodeOrARequestForAnInviteOnlyOne() {
        assertEquals(GroupPage.Offer.JOIN, GroupPage.offer(info(), metadataLoaded = true, requested = false))
        assertEquals(GroupPage.Offer.CODE_OR_REQUEST, GroupPage.offer(info(listOf("closed")), metadataLoaded = true, requested = false))
        assertEquals("a relay that hides its details", GroupPage.Offer.CODE_OR_REQUEST, GroupPage.offer(null, metadataLoaded = true, requested = false))
        assertEquals("still loading", GroupPage.Offer.JOIN, GroupPage.offer(null, metadataLoaded = false, requested = false))
        assertEquals(GroupPage.Offer.WAITING, GroupPage.offer(info(listOf("closed")), metadataLoaded = true, requested = true))
    }

    @Test fun newestThreeShowAndNewerOutsidersWaitBehindReveal() {
        val all = (1..7).map { message(it, "m$it", if (it in listOf(2, 5, 7)) bo else if (it == 6) cy else ann) }
        fun fold(m: GroupMessage, boShown: Boolean) = when {
            m.senderPubkey == cy -> GroupWebFold.Fold.BLOCKED
            m.senderPubkey == bo && !boShown -> GroupWebFold.Fold.OUTSIDE
            else -> GroupWebFold.Fold.SHOWN
        }
        val page = GroupPage.activity(all) { fold(it, boShown = false) }
        assertEquals(listOf("m4", "m3", "m1"), page.rows.map { it.content })
        assertEquals(listOf("m7", "m5", "m2"), page.held.map { it.content })
        val open = GroupPage.activity(all) { fold(it, boShown = true) }
        assertEquals(listOf("m7", "m5", "m4"), open.rows.map { it.content })
        assertTrue(open.held.isEmpty())
    }

    @Test fun heldRowSaysWhatIsWaiting() {
        val photo = message(1, "look https://img.example/a.jpg")
        assertEquals("Photo and message from outside your web", GroupPage.heldLabel(listOf(photo), GroupPage::parts))
        assertEquals("2 messages from outside your web", GroupPage.heldLabel(listOf(photo, message(2, "x")), GroupPage::parts))
    }

    @Test fun mediaIsNewestFirstAndOnce() {
        val all = listOf(message(1, "https://img.example/a.jpg"), message(2, "https://img.example/b.mp4"), message(3, "again https://img.example/a.jpg"))
        val media = GroupPage.media(all, GroupPage::parts)
        assertEquals(listOf("https://img.example/a.jpg" to false, "https://img.example/b.mp4" to true), media.map { it.url to it.isVideo })
    }

    @Test fun linksLeaveOutPhotosAndUnnamedBlobs() {
        val blob = "https://blob.example/" + "e".repeat(64)
        val all = listOf(
            message(1, "map: https://www.trail.example/loop/, ok"), message(2, "https://img.example/a.jpg $blob"),
            message(3, "https://weather.example/sunday"), message(4, "https://weather.example/sunday"),
        )
        val links = GroupPage.links(all, parts = GroupPage::parts)
        assertEquals(listOf("weather.example/sunday", "trail.example/loop"), links.map { GroupPage.shortLink(it.url) })
        assertEquals(4L, links.first().createdAt)
        assertEquals(1, GroupPage.links(all, limit = 1, parts = GroupPage::parts).size)
    }

    @Test fun adminsThenFollowsThenOthersEachOnce() {
        val people = GroupPage.people(listOf(person(ann, "king")), listOf(bo, cy, ann, di).map { person(it) }, listOf(di, ann, di, "f".repeat(64)))
        assertEquals(listOf(ann), people.admins.map { it.pubkey })
        assertEquals(listOf(di), people.follows.map { it.pubkey })
        assertEquals(listOf(bo, cy), people.others.map { it.pubkey })
        assertEquals(4, people.count)
        assertEquals("king", GroupPage.role(people.admins[0]))
        assertEquals("admin", GroupPage.role(person(bo)))
        assertEquals(0, GroupPage.people(null, null, listOf(di)).count)
    }

    @Test fun followsLine() {
        assertEquals("Ann, who you follow, is in it", GroupPage.followsLine(listOf("Ann"), 1))
        assertEquals("Ann and Bo, who you follow, are in it", GroupPage.followsLine(listOf("Ann", "Bo"), 2))
        assertEquals("Ann, Bo and 3 more you follow are in it", GroupPage.followsLine(listOf("Ann", "Bo"), 5))
    }

    @Test fun newCountIsOthersMessagesSinceYouLooked() {
        val all = listOf(message(1, "a"), message(2, "b"), message(3, "c"), message(4, "mine", di, mine = true))
        assertEquals(2, GroupUnread.newCount(all, 1))
        assertEquals(0, GroupUnread.newCount(all, null))
    }
}
