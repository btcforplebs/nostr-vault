package com.nostrvault.data.model.groups

import com.nostrvault.data.model.groups.GroupPresenceFaces.Face
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The group chat's "In voice" / "Active recently" faces (Apple twin #3307). */
class GroupPresenceFacesTest {
    private val me = "a".repeat(64)
    private val myOther = "b".repeat(64)
    private val friend = "c".repeat(64)
    private val stranger = "d".repeat(64)
    private val blockedFriend = "e".repeat(64)

    private val trusted = setOf(friend, blockedFriend)
    private val blocked = setOf(blockedFriend)
    private val own = setOf(me, myOther)

    @Test
    fun strangerShowsTheGroupPicture() {
        assertEquals(
            listOf(Face.Own(friend), Face.Group, Face.Own(me)),
            GroupPresenceFaces.faces(listOf(friend, stranger, me), trusted, blocked, own),
        )
    }

    @Test
    fun blockedLosesTheirFaceEvenInsideTheWeb() {
        assertFalse(GroupPresenceFaces.showsFace(blockedFriend, trusted, blocked, own))
    }

    @Test
    fun yourAccountsAlwaysShow() {
        assertTrue(GroupPresenceFaces.showsFace(myOther, emptySet(), emptySet(), own))
        assertTrue(GroupPresenceFaces.showsFace(me.uppercase(), trusted, blocked, own))
    }

    @Test
    fun webNotLoadedFailsClosed() {
        assertEquals(listOf(Face.Group, Face.Own(me)), GroupPresenceFaces.faces(listOf(friend, me), emptySet(), emptySet(), own))
    }

    @Test
    fun capsAtThreeFaces() {
        assertEquals(3, GroupPresenceFaces.faces(List(6) { friend }, trusted, blocked, own).size)
    }
}
