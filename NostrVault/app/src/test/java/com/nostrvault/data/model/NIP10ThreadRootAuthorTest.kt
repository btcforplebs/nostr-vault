package com.nostrvault.data.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class NIP10ThreadRootAuthorTest {
    private val starter = "a".repeat(64)
    private val parent = "b".repeat(64)
    private val other = "c".repeat(64)

    @Test
    fun commentNamesTheRootAuthorInUppercaseP() {
        val tags = listOf(listOf("E", "r"), listOf("P", starter), listOf("e", "x", "", parent), listOf("p", parent))
        assertEquals(starter, NIP10Thread.rootAuthor(1111, tags))
    }

    @Test
    fun rootTagPubkeySlotWinsOverPTags() {
        val tags = listOf(listOf("e", "r", "", "root", starter.uppercase()), listOf("e", "x", "", "reply", parent), listOf("p", other))
        assertEquals(starter, NIP10Thread.rootAuthor(1, tags))
    }

    @Test
    fun otherwiseTheFirstP() {
        val tags = listOf(listOf("e", "m", "", "mention", other), listOf("e", "r", "", "root"), listOf("p", starter), listOf("p", parent))
        assertEquals(starter, NIP10Thread.rootAuthor(1, tags))
        assertNull(NIP10Thread.rootAuthor(1, listOf(listOf("e", "r"))))
    }
}
