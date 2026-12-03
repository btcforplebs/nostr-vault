package com.nostrvault.data.model.groups

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The tags an admin sends (GroupAdminFrames), matched to Apple's (Tory, nv-ui). */
class GroupAdminFramesTest {
    private val ref = GroupRef("wss://gang.nostrvault.app", "abc123def456")
    private val details = GroupAdminFrames.Details("Gang", "  hi  ", "https://x.example/p.jpg", closed = true)

    @Test fun idsAndCodesUseTheirAlphabets() {
        repeat(200) {
            val id = GroupAdminFrames.newGroupId()
            assertEquals(12, id.length)
            assertTrue(id, GroupRef.isValidId(id) && id.all { it in 'a'..'z' || it in '0'..'9' })
            val code = GroupAdminFrames.newInviteCode()
            assertEquals(10, code.length)
            assertTrue(code, code.none { it in "01oli" } && code.all { it in "23456789abcdefghjkmnpqrstuvwxyz" })
        }
    }

    @Test fun newGroupMetadataIsFullAndPublic() {
        assertEquals(
            listOf(
                listOf("h", "abc123def456"), listOf("name", "Gang"), listOf("about", "hi"),
                listOf("picture", "https://x.example/p.jpg"), listOf("closed"), listOf("public"),
            ),
            GroupAdminFrames.metadataTags(ref, details),
        )
        assertEquals(listOf("picture", ""), GroupAdminFrames.metadataTags(ref, details.copy(picture = ""))[3])
        assertEquals(listOf("open"), GroupAdminFrames.metadataTags(ref, details.copy(closed = false))[4])
    }

    @Test fun editCarriesEveryOther39000TagAndAddsPublicOnlyWhenNeither() {
        val event = GroupWireEvent.of(
            "1".repeat(64), "a".repeat(64), 1, GroupKinds.METADATA,
            listOf(
                listOf("d", "abc123def456"), listOf("name", "Old"), listOf("about", "a"), listOf("picture", ""),
                listOf("private"), listOf("open"), listOf("livekit"), listOf("supported_kinds", "9", "7"), listOf("-"),
            ),
            "",
        )
        val info = GroupInfo.from(event, ref)!!
        assertEquals(listOf(listOf("private"), listOf("livekit"), listOf("supported_kinds", "9", "7")), info.kept)
        val tags = GroupAdminFrames.metadataTags(ref, GroupAdminFrames.Details.from(info).copy(name = "New"), info.kept)
        assertEquals(
            listOf(
                listOf("h", "abc123def456"), listOf("name", "New"), listOf("about", "a"), listOf("picture", ""), listOf("open"),
                listOf("private"), listOf("livekit"), listOf("supported_kinds", "9", "7"),
            ),
            tags,
        )
        assertFalse("never both public and private", tags.contains(listOf("public")))
    }

    @Test fun moderationTags() {
        assertEquals(listOf(listOf("h", "abc123def456")), GroupAdminFrames.createTags(ref))
        assertEquals(listOf(listOf("h", "abc123def456"), listOf("p", "b".repeat(64))), GroupAdminFrames.removeTags(ref, "B".repeat(64)))
        assertEquals(listOf(listOf("h", "abc123def456"), listOf("e", "c".repeat(64))), GroupAdminFrames.deleteEventTags(ref, "c".repeat(64)))
        assertEquals(listOf(listOf("h", "abc123def456"), listOf("code", "k7m2")), GroupAdminFrames.inviteTags(ref, "k7m2"))
        assertEquals(listOf(listOf("h", "abc123def456")), GroupAdminFrames.deleteGroupTags(ref))
    }

    @Test fun adminOnlyWhenListed() {
        val admins = listOf(GroupMember("b".repeat(64), listOf("admin")))
        assertTrue(GroupAdminFrames.isAdmin(admins, "B".repeat(64)))
        assertFalse(GroupAdminFrames.isAdmin(admins, "c".repeat(64)))
        assertFalse(GroupAdminFrames.isAdmin(null, "b".repeat(64)))
        assertFalse(GroupAdminFrames.isAdmin(admins, ""))
    }

    @Test fun onlyTheAdminRoleGetsTheGroupWideTools() {
        val admins = listOf(GroupMember("b".repeat(64), listOf("admin")), GroupMember("c".repeat(64), listOf("moderator")))
        assertTrue(GroupAdminFrames.isFullAdmin(admins, "b".repeat(64)))
        assertTrue("a moderator still removes and deletes", GroupAdminFrames.isAdmin(admins, "c".repeat(64)))
        assertFalse(GroupAdminFrames.isFullAdmin(admins, "c".repeat(64)))
    }

    @Test fun inviteTextHasLinkAddressAndCode() {
        val text = GroupAdminFrames.inviteText("Gang", ref, "k7m2p9x4qa")
        assertTrue(text.contains("nostrvault://group?ref=gang.nostrvault.app%27abc123def456&code=k7m2p9x4qa"))
        assertTrue(text.contains("Group: gang.nostrvault.app'abc123def456"))
        assertTrue(text.contains("Invite code: k7m2p9x4qa"))
    }
}
